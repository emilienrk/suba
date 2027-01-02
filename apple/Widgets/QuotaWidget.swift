import AppIntents
import SubaCore
import SubaUI
import SwiftUI
import WidgetKit

/// What is left of each subscription, and when it starts again.
struct QuotaWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: QuotaGlance.kind, intent: QuotaChoice.self, provider: Provider()) { QuotaView(moment: $0.moment) }
            .configurationDisplayName("Quotas")
            .description("Ce qu’il reste de tes abonnements, et quand ils repartent.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct QuotaChoice: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Quotas"
    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .systemMedium) {
            Summary {
                \.$first
                \.$second
            }
        } otherwise: {
            Summary { \.$first }
        }
    }

    @Parameter(title: "Abonnement") var first: SubscriptionEntity?
    @Parameter(title: "Second abonnement") var second: SubscriptionEntity?
}

struct SubscriptionEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Abonnement"
    static let defaultQuery = SubscriptionQuery()
    /// The widget chooses.
    static let automatic = Self(id: "", name: String(localized: "Automatique"))

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SubscriptionQuery: EntityQuery {
    func suggestedEntities() async -> [SubscriptionEntity] {
        guard case .known(let quotas) = QuotaGlance.kept() else { return [.automatic] }
        return [.automatic] + quotas.subscriptions.map { SubscriptionEntity(id: $0.name, name: $0.label) }
    }

    /// The choice outlives the quotas, which are erased with the pairing.
    func entities(for ids: [String]) async -> [SubscriptionEntity] {
        let known = await suggestedEntities()
        return ids.map { id in known.first { $0.id == id } ?? SubscriptionEntity(id: id, name: Backend.name(id)) }
    }

    func defaultResult() async -> SubscriptionEntity? { .automatic }
}

// MARK: When it changes

private struct Entry: TimelineEntry {
    let moment: QuotaGlance.Moment

    var date: Date { moment.date }
}

private struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { entries(.example, QuotaChoice(), context)[0] }

    /// The gallery shows what the widget is for, even when nothing is known yet.
    func snapshot(for choice: QuotaChoice, in context: Context) async -> Entry {
        let kept = QuotaGlance.kept()
        if context.isPreview, kept == .unpaired || kept == .unknown { return placeholder(in: context) }
        return entries(kept, choice, context)[0]
    }

    func timeline(for choice: QuotaChoice, in context: Context) async -> Timeline<Entry> {
        let glance = await QuotaReader.shared.read()
        return Timeline(entries: entries(glance, choice, context), policy: .after(glance.nextReading()))
    }

    private func entries(_ glance: QuotaGlance, _ choice: QuotaChoice, _ context: Context) -> [Entry] {
        let wishes = [choice.first, choice.second].prefix(context.family == .systemMedium ? 2 : 1).map { $0?.id }
        return glance.moments(wishes, preferred: SharedFolder.group?.snapshot()?.agents.first?.backend).map(Entry.init)
    }
}

// MARK: What it shows

private struct QuotaView: View {
    let moment: QuotaGlance.Moment
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let isAccessory = family == .accessoryCircular || family == .accessoryRectangular
        Group {
            switch family {
            case .accessoryCircular: QuotaCircle(moment: moment)
            case _ where moment.problem != nil:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Quotas").font(.headline).foregroundStyle(Palette.text).widgetAccentable()
                    Text(moment.problem?.words ?? "").font(.footnote).foregroundStyle(Palette.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isAccessory ? .leading : .topLeading)
                .accessibilityElement(children: .combine)
            case .accessoryRectangular: ForEach(moment.subscriptions) { QuotaLines(subscription: $0, moment: moment) }
            default:
                HStack(spacing: 16) {
                    ForEach(moment.subscriptions) { QuotaCard(subscription: $0, moment: moment) }
                }
            }
        }
        .containerBackground(isAccessory ? .clear : Palette.card, for: .widget)
        // Without a server, the app opens on its pairing.
        .widgetURL(moment.problem == .unpaired ? nil : URL(string: "suba://settings/usage"))
    }
}

/// On the home screen: the limit that stops the work first, then those of the others that have room.
private struct QuotaCard: View {
    let subscription: Usage.Subscription
    let moment: QuotaGlance.Moment
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let windows = subscription.byUrgency(at: moment.date)
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(subscription.label).font(.headline).foregroundStyle(Palette.text)
                if let window = windows.first { first(window) } else { Text(subscription.habit ?? subscription.silence).lineLimit(3) }
            }
            .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                ForEach((0..<windows.count).reversed(), id: \.self) { others(windows.dropFirst().prefix($0)) }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            if let date = moment.statement(of: subscription) { Text("relevé \(date.moment(from: moment.date))").fixedSize(horizontal: false, vertical: true) }
        }
        .font(.caption)
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)  // a widget does not grow with its text
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func first(_ window: Usage.Window) -> some View {
        let left = window.left(at: moment.date)
        Text(window.name).truncationMode(.middle).minimumScaleFactor(1)  // smaller, it would move what is under it
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(left) %").font(.title.weight(.semibold)).foregroundStyle(Palette.text).layoutPriority(1)
            Text("restants")
        }
        // Tinted, the home screen only keeps the opacity of a color.
        QuotaBar(percent: Double(left), isLow: window.isLow(at: moment.date), track: mode == .fullColor ? Palette.field : .primary.opacity(0.2))
            .widgetAccentable()
        if let date = window.resetsAt {
            let isOver = window.isOver(at: moment.date)
            ViewThatFits(in: .horizontal) {
                ForEach([date.moment(from: moment.date), date.briefMoment(from: moment.date)], id: \.self) { Text(isOver ? "reparti \($0)" : "repart \($0)") }
            }
        }
    }

    private func others(_ windows: ArraySlice<Usage.Window>) -> some View {
        VStack(spacing: 2) {
            ForEach(windows, id: \.label) { window in
                HStack(spacing: 4) {
                    Text(window.name).truncationMode(.middle).minimumScaleFactor(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(window.left(at: moment.date)) %").layoutPriority(1)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// On the lock screen: the name, and the two limits that stop the work first. There is only room for the date of the first one.
private struct QuotaLines: View {
    let subscription: Usage.Subscription
    let moment: QuotaGlance.Moment

    var body: some View {
        let windows = subscription.byUrgency(at: moment.date).prefix(2)
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(subscription.label).font(.headline).widgetAccentable().layoutPriority(1)
                Spacer(minLength: 0)
                if let date = moment.statement(of: subscription) {
                    Text("relevé \(date.briefMoment(from: moment.date))")
                } else if let window = windows.first, let date = window.resetsAt, !window.isOver(at: moment.date) {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.clockwise").imageScale(.small).accessibilityLabel("\(window.name), repart")
                        Text(date.briefMoment(from: moment.date))
                    }
                }
            }
            ForEach(windows, id: \.label) { window in
                HStack(spacing: 6) {
                    Text(window.name).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(window.left(at: moment.date)) %").fontWeight(.semibold).layoutPriority(1)
                        .accessibilityLabel("\(window.left(at: moment.date)) % restants")
                }
            }
            if windows.isEmpty { Text(subscription.silence).lineLimit(2) }
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct QuotaCircle: View {
    let moment: QuotaGlance.Moment

    var body: some View {
        if let subscription = moment.subscriptions.first, let window = subscription.byUrgency(at: moment.date).first {
            let left = window.left(at: moment.date), statement = moment.statement(of: subscription)
            Gauge(value: Double(left), in: 0...100) {} currentValueLabel: {
                VStack(spacing: 0) {
                    Text("\(left)").font(.title3.weight(.semibold))
                    Text(subscription.label).font(.system(size: 9)).minimumScaleFactor(0.7).lineLimit(1)
                }
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .opacity(statement == nil ? 1 : 0.5)  // no room for the date of an old statement
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(subscription.label), \(window.name)")
            .accessibilityValue(statement.map { "\(left) % restants, relevé \($0.moment(from: moment.date))" } ?? "\(left) % restants")
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "gauge.with.dots.needle.0percent").font(.title)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(moment.problem.map { Text($0.words) } ?? Text(moment.subscriptions.first?.silence ?? ""))
        }
    }
}

// MARK: Words

extension QuotaGlance.Moment.Problem {
    fileprivate var words: LocalizedStringKey {
        switch self {
        case .unpaired: "Cet iPhone n’est relié à aucun serveur."
        case .silent: "Ton serveur ne répond pas."
        case .noEngine: "Aucun moteur n’est installé sur le serveur."
        }
    }
}
