import SubaCore
import SwiftUI
import WidgetKit

/// « Ce qui t’attend »: the questions of the agents, those that work, and what is new.
struct GlanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Glance.widget, provider: GlanceProvider()) { GlanceView(entry: $0) }
            .configurationDisplayName("Ce qui t’attend")
            .description("Réponds à tes agents, vois ceux qui travaillent et ce qu’il y a de nouveau.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular])
            .pushHandler(GlancePush.self)
    }
}

struct GlanceEntry: TimelineEntry {
    var date = Date.now
    var reading: Glance.Reading
    /// By id.
    var agents: [String: SharedFolder.Snapshot.Agent] = [:]

    /// In a stack of widgets, iOS brings this one forward while a question waits.
    var relevance: TimelineEntryRelevance? { TimelineEntryRelevance(score: Float(reading.glance?.questions.count ?? 0)) }
}

private struct GlanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> GlanceEntry { .example }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (GlanceEntry) -> Void) {
        if context.isPreview { return completion(.example) }
        Task { completion(await .read()) }
    }

    /// Apple says when something has changed, but promises nothing.
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<GlanceEntry>) -> Void) {
        Task { completion(Timeline(entries: [await .read()], policy: .after(.now + 30 * 60))) }
    }
}

extension GlanceEntry {
    fileprivate static func read() async -> GlanceEntry {
        let push = await WidgetCenter.shared.currentPushInfo.map { DeviceChanges.Push($0.token) }
        let reading = await Glance.read(Credentials.load().map { API($0) }, .group, push: push)
        let agents = SharedFolder.group?.snapshot()?.agents ?? []
        return GlanceEntry(reading: reading, agents: Dictionary(agents.map { ($0.id, $0) }) { $1 })
    }

    /// In the gallery of widgets, with an agent of the user.
    fileprivate static var example: GlanceEntry {
        let agents = (SharedFolder.group?.snapshot()?.agents ?? []).prefix(1)
        return GlanceEntry(reading: .init(.example(agents.first?.id ?? "")), agents: Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) }))
    }
}

/// The token goes with each reading: this is for what changes between two of them.
struct GlancePush: WidgetPushHandler {
    func pushTokenDidChange(_ push: WidgetPushInfo, widgets: [WidgetInfo]) {
        if widgets.contains(where: { $0.kind == Glance.widget }) { return WidgetCenter.shared.reloadTimelines(ofKind: Glance.widget) }
        // The last one was taken away. If this does not reach the server, it forgets the token by itself after some days.
        guard let credentials = Credentials.load() else { return }
        Task { _ = try? await API(credentials).glance(push: nil) }
    }
}
