import SubaCore
import SubaUI
import SwiftUI

/// The conversations that the runs of a task made, the latest first.
struct TaskRuns: View {
    let task: String
    @Environment(Client.self) private var client
    @State private var rows: [ConversationRow]?
    @State private var errand = Errand()

    var body: some View {
        let known = client.tasks.first { $0.id == task }
        List(rows ?? []) { row in
            NavigationLink(value: Router.Chat(id: row.id)) { RunRow(row: row).frame(maxWidth: 760).frame(maxWidth: .infinity) }
                .navigationLinkIndicatorVisibility(.hidden)
                .archiving([row.id], isArchived: row.conversation.archived)
                .listRowInsets(EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("run")
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay { if rows?.isEmpty == true { Text("Rien ici pour l’instant.").foregroundStyle(Palette.muted) } }
        .background { Palette.background.ignoresSafeArea() }
        .offlineBanner(client)
        .navigationTitle(known?.title ?? rows?.first?.conversation.name ?? "")
        .navigationSubtitle(known?.isOnDemand == true ? Schedule.onDemand.words() : "")
        .inlineTitle()
        .toolbar {
            if let known, known.isOnDemand {
                Button("Lancer maintenant", systemImage: "play") { client.runTask(task, with: errand) }
                    .disabled(client.isOffline || known.last.result == .running || errand.isRunning)
            }
        }
        .alert(errand)
        .task { do { for try await found in client.store.following(.runs(of: task)) { rows = found } } catch {} }
    }
}

private struct RunRow: View {
    let row: ConversationRow
    @Environment(Client.self) private var client
    @Environment(\.dynamicTypeSize) private var typeSize

    private var conversation: Conversation { row.conversation }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        VStack(alignment: .leading, spacing: 2) {
            layout {
                Text(conversation.createdAt.day).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                Text(conversation.createdAt.formatted(date: .omitted, time: .shortened)).font(.subheadline).foregroundStyle(Palette.muted)
            }
            HStack(spacing: 8) {
                preview.font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).frame(maxWidth: .infinity, alignment: .leading)
                if conversation.unread > 0 { UnreadDot() }
            }
        }
        .foregroundStyle(conversation.archived ? Palette.muted : Palette.text)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(conversation.archived ? Text("Archivée") : Text(verbatim: ""))
    }

    private var preview: Text {
        if conversation.locked { return Text("Verrouillée").foregroundStyle(Palette.muted) }
        if row.isRefused { return Text("Un message n’est pas parti").foregroundStyle(Palette.danger) }
        if row.isAtWork, !client.isOffline { return Text("Répond en ce moment").foregroundStyle(Palette.live) }
        return Text(verbatim: conversation.preview.inUserWords.plain).foregroundStyle(Palette.muted)
    }
}

struct UnreadDot: View {
    var body: some View {
        Image(systemName: "circle.fill").font(.system(size: 10)).foregroundStyle(Palette.accent).accessibilityLabel("Non lu")
    }
}

/// The line of a task in a list of conversations: its latest run, for all of them.
struct TaskLine: View {
    let row: ConversationRow
    let task: String
    @Environment(Router.self) private var router

    var body: some View {
        Button { router.discussions = [.runs(of: task)] } label: { TaskRow(row: row, task: task) }
            .buttonStyle(.plain)
            .selectionDisabled()
            .archiving([row.id] + row.others, isArchived: row.conversation.archived)
            .listRowInsets(EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("discussion")
    }
}

/// A pile, and not a conversation: a square in the place of the face, how many it holds, and the mark of what opens a list.
private struct TaskRow: View {
    let row: ConversationRow
    let task: String
    @Environment(Client.self) private var client
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(Preferences.lastMessages) private var showsLast = false

    private var conversation: Conversation { row.conversation }
    private var isUnread: Bool { conversation.unread > 0 }

    var body: some View {
        let known = client.tasks.first { $0.id == task }
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize { pile }
            VStack(alignment: .leading, spacing: 2) {
                Text(known?.title ?? conversation.name).font(.body.weight(isUnread ? .bold : .medium)).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                if known?.isOnDemand == true { Text(Schedule.onDemand.words()).font(.subheadline).foregroundStyle(Palette.muted) }
                Text("^[\(row.others.count + 1) discussion](inflect: true) · \(conversation.activeAt.short)").font(.subheadline).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
            if isUnread {
                Text(conversation.unread, format: .number)
                    .font(.footnote.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22).background(Palette.accent, in: .capsule)
                    .accessibilityLabel("^[\(conversation.unread) message](inflect: true) à lire")
            }
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Palette.muted).accessibilityHidden(true)
        }
        .foregroundStyle(Palette.text)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre ses discussions")
    }

    private var pile: some View {
        RoundedRectangle(cornerRadius: 11).fill(Palette.card)
            .overlay { Icon.tasks.sized(20).foregroundStyle(Palette.link) }
            .frame(width: 38, height: 38)
            .background { RoundedRectangle(cornerRadius: 12).fill(Palette.field).frame(width: 31, height: 38).offset(y: -4) }
            .frame(width: showsLast ? 54 : 44, height: 44)
            .accessibilityHidden(true)
    }
}

extension Client {
    /// The task whose runs this line of a list of conversations opens. Null: it only stands for its own conversation.
    func task(behind row: ConversationRow) -> String? {
        guard let task = row.conversation.task, !row.conversation.archived else { return nil }
        return !row.others.isEmpty || tasks.contains { $0.id == task && $0.hasRuns } ? task : nil
    }
}

extension Router.Chat {
    @MainActor @ViewBuilder var screen: some View {
        if isTask { TaskRuns(task: id) } else { ChatScreen(destination: self).id([id, isIncognito ? "incognito" : ""]) }
    }
}

extension View {
    fileprivate func archiving(_ conversations: [String], isArchived: Bool) -> some View {
        modifier(ArchiveSwipe(conversations: conversations, isArchived: isArchived))
    }
}

private struct ArchiveSwipe: ViewModifier {
    let conversations: [String]
    let isArchived: Bool
    @Environment(Client.self) private var client

    func body(content: Content) -> some View {
        content.swipeActions(edge: .trailing) {
            Button(isArchived ? "Désarchiver" : "Archiver", systemImage: isArchived ? "tray.and.arrow.up" : "archivebox") {
                client.change(conversations, ConversationChanges(archived: !isArchived))
            }
            .tint(.gray)
        }
    }
}

extension Date {
    /// « Aujourd’hui », « Hier », « Lundi », « 12 décembre », « 12 décembre 2025 ».
    fileprivate var day: String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: .now)).day ?? 0
        return switch days {
        case ...0: String(localized: "Aujourd’hui")
        case 1: String(localized: "hier").capitalizedFirst
        case ..<7: formatted(.dateTime.weekday(.wide)).capitalizedFirst
        case ..<300: formatted(.dateTime.day().month(.wide))
        default: formatted(.dateTime.day().month(.wide).year())
        }
    }
}
