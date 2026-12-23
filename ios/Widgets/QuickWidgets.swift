import AppIntents
import SubaUI
import SwiftUI
import WidgetKit

/// One for each intent, in the control center, at the bottom of the lock screen and for the Action button.
struct QuickControl<Intent: QuickIntent>: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "quick.\(Intent.symbol)") {
            ControlWidgetButton(action: Intent()) { Label { Text(Intent.title) } icon: { Image(systemName: Intent.symbol) } }
        }
        .displayName(Intent.title)
    }
}

/// The three of them, on the home screen and on the lock screen.
struct QuickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "quick", provider: Still()) { _ in QuickView() }
            .configurationDisplayName("Accès rapides")
            .description("Écris, dicte ou envoie une photo dans une nouvelle discussion.")
            .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}

/// Only one, which the user chooses: a circle has no room for more.
struct QuickCircle: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "quick.circle", intent: QuickChoice.self, provider: Chosen()) { entry in
            ZStack {
                AccessoryWidgetBackground()
                switch entry.action {
                case .conversation: QuickButton<NewConversationIntent>().font(.title2)
                case .dictation: QuickButton<DictateIntent>().font(.title2)
                case .photo: QuickButton<SendPhotoIntent>().font(.title2)
                }
            }
            .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Accès rapide")
        .description("Dicter, sauf si tu choisis autre chose.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct QuickChoice: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Accès rapide"

    @Parameter(title: "Action", default: .dictation) var action: QuickAction
}

enum QuickAction: String, AppEnum {
    case conversation, dictation, photo

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Action"
    static let caseDisplayRepresentations: [QuickAction: DisplayRepresentation] = [
        .conversation: "Nouvelle discussion", .dictation: "Dicter", .photo: "Envoyer une photo",
    ]
}

// MARK: What they show

private struct QuickButton<Intent: QuickIntent>: View {
    var body: some View {
        Button(intent: Intent()) { Image(systemName: Intent.symbol).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect) }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(Intent.title))
    }
}

private struct QuickView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular {
            HStack(spacing: 6) {
                Group {
                    QuickButton<NewConversationIntent>()
                    QuickButton<DictateIntent>()
                    QuickButton<SendPhotoIntent>()
                }
                .font(.title3)
                .background { AccessoryWidgetBackground().clipShape(.rect(cornerRadius: 12)) }
            }
            .containerBackground(.clear, for: .widget)
        } else {
            VStack(spacing: 8) {
                Button(intent: NewConversationIntent()) {
                    VStack(alignment: .leading) {
                        Image(systemName: NewConversationIntent.symbol).font(.title3.weight(.semibold))
                        Spacer(minLength: 0)
                        Text(NewConversationIntent.title).font(.footnote.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(10)
                    .foregroundStyle(.white)
                    .background(Palette.accent, in: .rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                HStack(spacing: 8) {
                    QuickButton<DictateIntent>().background(Palette.field, in: .rect(cornerRadius: 14))
                    QuickButton<SendPhotoIntent>().background(Palette.field, in: .rect(cornerRadius: 14))
                }
                .font(.title3.weight(.semibold))
                .foregroundStyle(Palette.link)
            }
            .containerBackground(Palette.card, for: .widget)
        }
    }
}

// MARK: Nothing in them ever changes

private struct Entry: TimelineEntry {
    var date = Date.now
    var action = QuickAction.dictation
}

private struct Still: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry() }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry()], policy: .never))
    }
}

private struct Chosen: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry() }
    func snapshot(for choice: QuickChoice, in context: Context) async -> Entry { Entry(action: choice.action) }
    func timeline(for choice: QuickChoice, in context: Context) async -> Timeline<Entry> {
        Timeline(entries: [Entry(action: choice.action)], policy: .never)
    }
}
