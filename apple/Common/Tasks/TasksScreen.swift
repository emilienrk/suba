import SubaCore
import SubaUI
import SwiftUI

/// Tasks are made in a conversation, and changed here.
struct TasksScreen: View {
    enum Kind { case upcoming, recurring }

    /// The only ones that it shows, where each kind has its own way in. Null: the user goes from one to the other here.
    var only: Kind?
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var unread: Set<String> = []
    /// Null until the user chooses: what has a date, if there is any.
    @State private var chosen: Kind?
    @State private var isUnfolded = false
    @State private var showsHistory = false

    private var kind: Kind { only ?? chosen ?? (client.tasks.contains(where: \.once) ? .upcoming : .recurring) }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.tasks) {
            Group {
                if only == .upcoming, !client.tasks.contains(where: \.once) {
                    ContentUnavailableView { Label { Text("Rien de prévu") } icon: { Icon.tasks.sized(56) } } description: { Text(Self.adviceOnce) }
                        .foregroundStyle(Palette.text, Palette.muted).frame(maxHeight: .infinity)
                } else if client.tasks.isEmpty {
                    ContentUnavailableView { Label { Text("Aucune tâche") } icon: { Icon.tasks.sized(56) } } description: { Text(Self.advice) }
                        .foregroundStyle(Palette.text, Palette.muted).frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if only == nil { choice }
                            switch kind {
                            case .upcoming: upcoming
                            case .recurring: cards(client.tasks.recurring)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .background { Palette.background.ignoresSafeArea() }
            .switches()
            .offlineBanner(client)
            .navigationTitle(only.map { $0 == .upcoming ? "À venir" : "Récurrent" } ?? "Tâches")
            .toolbarTitleDisplayMode(.inlineLarge)
            .navigationDestination(for: Router.Chat.self) { $0.screen }
        }
        .task { do { for try await found in client.store.unreadTasks() { unread = found } } catch {} }
    }

    private var choice: some View {
        Picker("Tâches", selection: Binding { kind } set: { chosen = $0 }) {
            Text("À venir").tag(Kind.upcoming)
            Text("Récurrent").tag(Kind.recurring)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.bottom, 6)
    }

    @ViewBuilder private var upcoming: some View {
        if !client.tasks.over.isEmpty { over }
        cards(client.tasks.upcoming)
        if !client.tasks.done.isEmpty { history }
    }

    private func cards(_ tasks: [ScheduledTask]) -> some View {
        ForEach(tasks) { TaskCard(task: $0, isUnread: unread.contains($0.id)) }
    }

    /// Folded, they only say how many they hold.
    @ViewBuilder private var over: some View {
        fold("À traiter", client.tasks.over.count, isUnfolded: $isUnfolded, isCalling: true).accessibilityIdentifier("over")
        if isUnfolded {
            cards(client.tasks.over)
            Divider().padding(.vertical, 8)
        }
    }

    @ViewBuilder private var history: some View {
        fold("Historique", client.tasks.done.count, isUnfolded: $showsHistory, isCalling: false).accessibilityIdentifier("history")
        if showsHistory { cards(client.tasks.done) }
    }

    private func fold(_ name: LocalizedStringKey, _ count: Int, isUnfolded: Binding<Bool>, isCalling: Bool) -> some View {
        Button { withAnimation { isUnfolded.wrappedValue.toggle() } } label: {
            HStack(spacing: 8) {
                Text(name).font(.headline).foregroundStyle(isCalling ? Palette.text : Palette.muted)
                Text(count, format: .number).font(.subheadline.bold()).foregroundStyle(isCalling ? .white : Palette.muted)
                    .padding(.horizontal, 7).frame(minWidth: 24, minHeight: 24).background(isCalling ? Palette.accent : Palette.field, in: .capsule)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(Palette.muted)
                    .rotationEffect(.degrees(isUnfolded.wrappedValue ? 180 : 0)).accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: Touch.size + 4)
            .background(Palette.card, in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isUnfolded.wrappedValue ? "Déplié" : "Replié")
    }

    private static let adviceOnce: LocalizedStringKey = "Pour en ajouter, demande-le dans une discussion : « demain à 18 h, rappelle-moi d’appeler Paul »."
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
            if task.isOver {
                round("Fait", "checkmark", action: finish).accessibilityLabel("Fait, \(task.title)")
            } else if task.doneAt != nil {
                round("Annuler", "arrow.uturn.backward", action: unfinish).accessibilityLabel("Annuler, \(task.title)")
            } else if task.isOnDemand {
                round("Lancer maintenant", "play", action: run).accessibilityLabel("Lancer maintenant, \(task.title)")
            } else {
                ServerToggle(isOn: task.nextRun != nil) { isOn in
                    var changes = TaskChanges()
                    changes.paused = !isOn
                    try await client.api.changeTask(task.id, changes)
                } label: { Text(task.title) }
                .labelsHidden()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Palette.card, in: .rect(cornerRadius: 20))
        .menuShape(.rect(cornerRadius: 20))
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

    private func round(_ name: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(name, systemImage: symbol, action: action)
            .labelStyle(.iconOnly).font(.headline).foregroundStyle(Palette.text)
            .frame(width: Touch.size, height: Touch.size).background(Palette.field, in: .circle).contentShape(.circle)
            .buttonStyle(.plain).disabled(isRunning || client.isOffline || errand.isRunning)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(task.title).font(.headline)
                if isUnread { UnreadDot() }
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
                if task.isOnDemand { Text(who) } else { Text("\(task.scheduleWords) · \(who)") }
            }
            .font(.subheadline).foregroundStyle(Palette.muted)
            if let last { Text(last).font(.footnote).foregroundStyle(isRunning ? Palette.live : task.last.result.isBad ? Palette.danger : Palette.muted) }
            if let done = task.doneAt {
                Text("Fait \(done.moment())").font(.footnote).foregroundStyle(Palette.muted)
            } else if !task.isOver { Text(next).font(.footnote).foregroundStyle(Palette.muted) }
        }
        .foregroundStyle(Palette.text)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var symbol: String {
        if task.isReminder { return "bell" }
        return task.builtin ? "gearshape" : task.command.isEmpty ? "person.crop.circle" : "terminal"
    }

    private var who: String {
        if task.builtin { return "Suba" }
        if task.isReminder { return String(localized: "rappel") }
        return task.command.isEmpty ? agent?.name ?? "" : String(localized: "script")
    }

    /// Null before the first run.
    private var last: String? {
        guard let result = task.last.result, let date = task.last.startedAt else { return nil }
        let when = date.moment()
        switch result {
        case .running: return isRunning ? String(localized: "Travaille en ce moment") : String(localized: "Lancée \(when)")
        case .succeeded where task.isReminder: return String(localized: "Envoyé \(when)")
        case .succeeded where task.last.message == nil: return String(localized: "Terminée \(when), rien à dire")
        case .succeeded: return task.rings ? String(localized: "Envoyée \(when)") : String(localized: "Envoyée \(when), sans sonner")
        case .failed: return String(localized: "A échoué \(when)")
        case .stopped: return String(localized: "Arrêtée \(when)")
        case .interrupted: return String(localized: "Coupée \(when) par un redémarrage du serveur")
        case .unknown: return String(localized: "Lancée \(when)")
        }
    }

    private var next: String {
        if task.isOnDemand { return Schedule.onDemand.words() }
        guard let date = task.nextRun else { return String(localized: "En pause") }
        return date <= .now ? String(localized: "Sur le point de partir") : String(localized: "Prochaine fois \(date.moment())")
    }

    @ViewBuilder private var menu: some View {
        if task.doneAt != nil {
            Button("Annuler", systemImage: "arrow.uturn.backward", action: unfinish).disabled(client.isOffline)
            Button("Supprimer", systemImage: "trash", role: .destructive) { isDeleting = true }.disabled(client.isOffline)
        } else {
            choices
        }
    }

    @ViewBuilder private var choices: some View {
        if task.isOver {
            Button("Fait", systemImage: "checkmark", action: finish).disabled(isRunning || client.isOffline)
            if !task.prompt.isEmpty, task.conversation != nil {
                Button("Fait, et préviens l’agent", systemImage: "bubble.left.and.text.bubble.right") {
                    errand.run { try await client.api.finishTask(task.id, wake: true) }
                }
                .disabled(isRunning || client.isOffline)
            }
            Divider()
        }
        Button("Lancer maintenant", systemImage: "play", action: run).disabled(isRunning || client.isOffline)
        if !task.builtin {
            Button("Changer l’horaire", systemImage: "clock") { isScheduling = true }.disabled(client.isOffline)
            Button(task.rings ? "Ne plus sonner" : "Sonner", systemImage: task.rings ? "bell.slash" : "bell") { change { $0.ring = !task.rings } }
                .disabled(client.isOffline)
            Menu("Changer d’agent", systemImage: "person.crop.circle") {
                choice(String(localized: "Par défaut"), isOn: task.agent == nil) { $0.agent = .some(nil) }
                ForEach(client.agents) { agent in choice(agent.name, isOn: task.agent == agent.id) { $0.agent = agent.id } }
            }
            if task.once, task.own != nil {
                choice(String(localized: "Sa propre discussion"), isOn: task.own == true) { $0.own = task.own != true }
                    .disabled(client.isOffline)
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

    /// What it said stays in its conversation.
    private func finish() {
        errand.run {
            do {
                try await client.api.finishTask(task.id)
            } catch let error as APIError where error.code == .notFound {
                try await client.api.deleteTask(task.id)  // an older server has no history
            }
        }
    }

    private func unfinish() { errand.run { try await client.api.unfinishTask(task.id) } }

    private func run() { client.runTask(task.id, with: errand) }

    private func change(_ edit: (inout TaskChanges) -> Void) {
        var changes = TaskChanges()
        edit(&changes)
        errand.run { [changes] in try await client.api.changeTask(task.id, changes) }
    }
}

extension Client {
    func runTask(_ id: String, with errand: Errand) {
        errand.run([.conflict: String(localized: "Elle travaille déjà.")]) { try await self.api.runTask(id) }
    }
}

extension ScheduledTask {
    /// The server's own have an English name.
    var title: String { builtin && id == "updates" ? String(localized: "Mises à jour des moteurs") : name }

    /// A date without a time zone is the server's: `nextRun` is the exact moment.
    fileprivate var scheduleWords: String {
        if once, let nextRun { return Schedule.once(nextRun).words() }
        return Schedule(schedule).words()
    }
}

extension ScheduledTask.Run.Result? {
    fileprivate var isBad: Bool { self == .failed || self == .interrupted }
}
