import SubaCore
import SubaUI
import SwiftUI

/// A conversation in the sidebar. The colors of the system: they follow the line when it is selected.
struct SidebarRow: View {
    let row: ConversationRow
    @Environment(Client.self) private var client
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.backgroundProminence) private var prominence

    private var conversation: Conversation { row.conversation }
    private var isUnread: Bool { conversation.unread > 0 }
    /// Offline, nobody knows whether it still works.
    private var isAtWork: Bool { (row.isAtWork || row.crew != .idle) && !client.isOffline }
    private var isOnAccent: Bool { prominence == .increased }

    var body: some View {
        let agent = client.agent(conversation.agent)
        HStack(spacing: 10) {
            AvatarView(agent?.avatar, size: 32)
                .overlay { if isOnAccent { Circle().strokeBorder(.white.opacity(0.4)) } }  // it may have the color of the line
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: conversation.name).fontWeight(isUnread ? .semibold : .regular)
                    Spacer(minLength: 0)
                    if conversation.locked || conversation.pinned {
                        Image(systemName: conversation.locked ? "lock.fill" : "pin.fill").font(.caption2).foregroundStyle(.secondary)
                            .accessibilityLabel(conversation.locked ? "Verrouillée" : "Épinglée")
                    }
                    Text(verbatim: conversation.activeAt.short).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    preview.font(.subheadline)
                    Spacer(minLength: 0)
                    if isAtWork {
                        Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(color(Palette.live))
                            .symbolEffect(.pulse, isActive: !reduceMotion)
                            .accessibilityHidden(true)
                    } else if isUnread {
                        Text(conversation.unread, format: .number)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(isOnAccent ? Palette.accent : .white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(isOnAccent ? .white : Palette.accent, in: .capsule)
                            .accessibilityLabel("^[\(conversation.unread) message](inflect: true) à lire")
                    }
                }
            }
            .lineLimit(1)
        }
        .padding(.vertical, 4)
        .help(Text(verbatim: conversation.name))
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(verbatim: agent?.name ?? ""))
    }

    private func color(_ color: Color) -> AnyShapeStyle { isOnAccent ? AnyShapeStyle(.primary) : AnyShapeStyle(color) }

    private var preview: Text {
        if conversation.locked { return Text("Verrouillée").foregroundStyle(.secondary) }
        if row.isRefused { return Text("Un message n’est pas parti").foregroundStyle(color(Palette.danger)) }
        if isAtWork { return Text(row.occupation).foregroundStyle(color(row.crew == .asking ? Palette.link : Palette.live)) }
        return Text(verbatim: conversation.preview.inUserWords.plain).foregroundStyle(.secondary)
    }
}

/// A result of the search.
struct FoundRow: View {
    let found: Found

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: found.title).lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: found.at.short).font(.subheadline).foregroundStyle(.secondary)
            }
            Group {
                if found.locked { Label("Verrouillée", systemImage: "lock") } else if !found.extract.isEmpty { Text(verbatim: found.extract.plain).lineLimit(2) }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
