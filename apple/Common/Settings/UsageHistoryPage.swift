import SubaCore
import SubaUI
import SwiftUI

/// What the agents consumed, day after day.
struct UsageHistoryPage: View {
    @Environment(Client.self) private var client
    @State private var history = Remote<UsageHistory>()
    @State private var days = 7
    @State private var width: CGFloat = 358

    var body: some View {
        SettingsForm {
            RemoteRow(remote: history, retry: load)
            if let period = history.value?.last(days) {
                Section {
                    Picker("Période", selection: $days) {
                        Text("7 jours").tag(7)
                        Text("30 jours").tag(30)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if period.agents.isEmpty {
                        Text("Rien pour l’instant").foregroundStyle(Palette.muted)
                    } else {
                        ChartView(chart(period))
                            .environment(\.contentWidth, width)
                            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
                            .padding(.vertical, 4)
                            .id(days)  // the day that was touched is not at the same place in the other period
                    }
                }
                if !period.agents.isEmpty {
                    Section("Total") {
                        amount("Entrée", period.total.input, period.total)
                        amount("Sortie", period.total.output, period.total)
                        amount("Cache lu", period.total.cacheRead, period.total)
                    }
                    Section("Par agent") { ForEach(period.agents) { share($0) } }
                }
            }
        }
        .navigationTitle("Historique")
        .inlineTitle()
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
    }

    private func chart(_ period: UsageHistory.Period) -> Block.Chart {
        Block.Chart(kind: .bar, title: String(localized: "Entrée et sortie"), unit: String(localized: "jetons"), x: period.days,
                    series: [.init(name: "", values: period.amounts.map { Double($0.fresh) })])
    }

    private func amount(_ name: LocalizedStringKey, _ count: Int, _ of: UsageHistory.Amount) -> some View {
        LabeledContent(name) { TokenCount(count: count, isEstimated: of.isEstimated) }.accessibilityElement(children: .combine)
    }

    private func share(_ share: UsageHistory.Period.Share) -> some View {
        let agent = client.agent(share.id)
        return LabeledContent {
            TokenCount(count: share.amount.fresh, isEstimated: share.amount.isEstimated)
        } label: {
            HStack(spacing: 10) {
                if let agent { AvatarView(agent.avatar, size: 28).accessibilityHidden(true) }
                if let agent { Text(agent.name) } else { Text("Agents supprimés") }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        await history.load({ try await client.api.usageHistory(days: 30) },
                           saying: [.notFound: String(localized: "Ton serveur est trop ancien pour compter les jetons.")])
    }
}

/// « 1,2 M », or « ≈ 1,2 M » when a CLI did not tell it all.
private struct TokenCount: View {
    let count: Int
    let isEstimated: Bool

    var body: some View {
        let short = count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
        Text(verbatim: isEstimated ? "≈ \(short)" : short)
            .monospacedDigit()
            .foregroundStyle(Palette.muted)
            .accessibilityLabel(isEstimated ? Text("environ \(count.formatted()) jetons") : Text("\(count.formatted()) jetons"))
    }
}
