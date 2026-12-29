import SubaCore
import SubaUI
import SwiftUI

struct DiscussionRow: View {
    let row: ConversationRow
    @Environment(Client.self) private var client
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(Preferences.lastMessages) private var showsLast = false

    private var conversation: Conversation { row.conversation }
    private var isUnread: Bool { conversation.unread > 0 }
    /// Offline, nobody knows whether it still works.
    private var isAtWork: Bool { (row.isAtWork || row.crew != .idle) && !client.isOffline }

    var body: some View {
        let agent = client.agent(conversation.agent)
        Group {
            if isLarge {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        AvatarView(agent?.avatar, size: 54)
                        Spacer(minLength: 0)
                        marks
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        name.accessibilitySortPriority(1)
                        words(of: agent)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    AvatarView(agent?.avatar, size: showsLast ? 54 : 44)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            name
                            Spacer(minLength: 0)
                            marks
                        }
                        words(of: agent)
                    }
                }
            }
        }
        .foregroundStyle(Palette.text)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// The largest texts need the whole width, and more lines.
    private var isLarge: Bool { typeSize.isAccessibilitySize }

    private var name: some View {
        Text(conversation.name).font(.body.weight(isUnread ? .bold : .medium)).lineLimit(isLarge ? 3 : 1).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var marks: some View {
        if conversation.locked || conversation.pinned {
            Image(systemName: conversation.locked ? "lock" : "pin").font(.footnote)
                .foregroundStyle(Palette.muted)
                .accessibilityLabel(conversation.locked ? "Verrouillée" : "Épinglée")
        }
        Text(conversation.activeAt.short).font(.subheadline.weight(isUnread ? .semibold : .regular)).foregroundStyle(isUnread ? Palette.link : Palette.muted)
    }

    @ViewBuilder private func words(of agent: Agent?) -> some View {
        if showsLast { Text(agent?.name ?? "").font(.subheadline).foregroundStyle(Palette.muted) }
        HStack(spacing: 8) {
            // What happens in it takes the place of the agent, whose face is there.
            (showsLast ? preview : news ?? Text(agent?.name ?? "").foregroundStyle(Palette.muted)).font(.subheadline.weight(isUnread ? .medium : .regular)).lineLimit(isLarge ? 3 : 1)
            Spacer(minLength: 0)
            if isAtWork {
                Image(systemName: "circle.fill").font(.system(size: 10)).foregroundStyle(Palette.live)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                    .accessibilityHidden(true)
            } else if isUnread {
                Text(conversation.unread, format: .number)
                    .font(.footnote.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(Palette.accent, in: .capsule)
                    .accessibilityLabel("^[\(conversation.unread) message](inflect: true) à lire")
            }
        }
    }

    /// Null when nothing is under way.
    private var news: Text? {
        if row.isRefused { return Text("Un message n’est pas parti").foregroundStyle(Palette.danger) }
        if isAtWork { return Text(row.occupation).foregroundStyle(row.crew == .asking ? Palette.link : Palette.live) }
        return nil
    }

    private var preview: Text {
        if conversation.locked { return Text("Verrouillée").foregroundStyle(Palette.muted) }
        if let news { return news }
        return Text(verbatim: conversation.preview.inUserWords.plain).foregroundStyle(isUnread ? Palette.text : Palette.muted)
    }
}

extension ConversationRow {
    /// While its agent works, or those that work for it.
    var occupation: LocalizedStringKey {
        crew == .asking ? "Un agent attend ta réponse" : isAtWork ? "Répond en ce moment" : "Ses agents travaillent"
    }
}

extension String {
    /// A piece of Markdown on one line, without its marks.
    var plain: String {
        replacing(/[*`#|]+/, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing(/\ ([.,])/) { $0.1 }
    }
}

extension Date {
    /// « 14:32 », « hier », « dim. », « 12 déc. », « 12/12/25 ».
    var short: String {
        let calendar = Calendar.current, days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: .now)).day ?? 0
        return switch days {
        case ...0: formatted(date: .omitted, time: .shortened)
        case 1: String(localized: "hier")
        case ..<7: formatted(.dateTime.weekday(.abbreviated))
        case ..<300: formatted(.dateTime.day().month(.abbreviated))
        default: formatted(.dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits))
        }
    }
}
