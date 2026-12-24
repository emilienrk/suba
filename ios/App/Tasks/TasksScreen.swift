import SubaCore
import SubaUI
import SwiftUI

/// The scheduled tasks. They are made in a conversation, and changed here.
struct TasksScreen: View {
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var unread: Set<String> = []

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.tasks) {
            Group {
                if client.tasks.isEmpty {
                    ContentUnavailableView { Label { Text("Aucune tâche") } icon: { Icon.tasks.sized(56) } } description: { Text(Self.advice) }
                        .foregroundStyle(Palette.text, Palette.muted).frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            // Those of the server come last.
                            ForEach(client.tasks.filter { !$0.builtin } + client.tasks.filter(\.builtin)) {
                                TaskCard(task: $0, isUnread: unread.contains($0.id))
                            }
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
            .navigationDestination(for: Router.Chat.self) { $0.screen }
        }
        .task { do { for try await found in client.store.unreadTasks() { unread = found } } catch {} }
    }

    private static let advice: LocalizedStringKey = "Pour en créer une, demande-la dans une discussion : « tous les lundis à 9 h, liste mes rendez-vous »."
}

private struct TaskCard: View {
    let task: ScheduledTask
    let isUnread: Bool
    @Environment(Client.self) private var client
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
            Group {
                if let conversation = task.conversation {
                    NavigationLink(value: task.hasRuns ? Router.Chat.runs(of: task.id) : Router.Chat(id: conversation)) { words }
                        .accessibilityHint(task.hasRuns ? "Ouvre ses discussions" : "Ouvre sa discussion")
                } else {
                    Button { isNew = true } label: { words }
                }
            }
            .buttonStyle(.plain)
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
            Text(task.hasRuns ? "Ses discussions restent." : "Sa discussion reste.")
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
            HStack(spacing: 8) {
                Text(task.title).font(.headline)
                if isUnread { UnreadDot() }
            }
            Text("\(task.schedule(for: .now)) · \(who)").font(.subheadline).foregroundStyle(Palette.muted)
            if let last { Text(last).font(.footnote).foregroundStyle(isRunning ? Palette.live : task.last.result.isBad ? Palette.danger : Palette.muted) }
            Text(next).font(.footnote).foregroundStyle(Palette.muted)
        }
        .foregroundStyle(Palette.text)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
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
                choice(String(localized: "Par défaut"), isOn: task.agent == nil) { $0.agent = .some(nil) }
                ForEach(client.agents) { agent in choice(agent.name, isOn: task.agent == agent.id) { $0.agent = agent.id } }
            }
            if task.runs != nil, !task.once {
                Menu("Discussions", systemImage: "bubble.left.and.bubble.right") {
                    choice(String(localized: "Une par exécution"), isOn: task.runs == .apart) { $0.runs = .apart }
                    choice(String(localized: "Toutes ensemble"), isOn: task.runs == .together) { $0.runs = .together }
                    choice(String(localized: "Qui se suivent"), isOn: task.runs == .following) { $0.runs = .following }
                }
                .disabled(client.isOffline)
            }
            Divider()
            Button("Supprimer", systemImage: "trash", role: .destructive) { isDeleting = true }.disabled(client.isOffline)
        }
    }

    private func choice(_ name: String, isOn: Bool, _ edit: @escaping (inout TaskChanges) -> Void) -> some View {
        // Not a `Picker` nor a `Toggle`: iOS 27.3 disables them in the menu of a long press.
        Button { change(edit) } label: {
            if isOn { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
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
    var title: String { builtin && id == "updates" ? String(localized: "Mises à jour des moteurs") : name }

    /// A date without a time zone is the server's: `nextRun` is the exact moment.
    fileprivate func schedule(for now: Date) -> String {
        if once, let nextRun { return Schedule.once(nextRun).words() }
        return Schedule(schedule).words()
    }
}

extension ScheduledTask.Run.Result? {
    fileprivate var isBad: Bool { self == .failed || self == .interrupted }
}
