import SubaCore
import SwiftUI

/// What the user asked to be told, at its time.
struct ReminderView: View {
    let reminder: Block.Reminder
    @ScaledMetric(relativeTo: .callout) private var tile: CGFloat = 44

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bell")
                .font(.title3)
                .frame(width: min(tile, 64), height: min(tile, 64))
                .background(Palette.field, in: .rect(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(reminder.title).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if reminder.text != reminder.title { Text(reminder.text).font(.callout) }
                Text("Rappel, \(reminder.at.moment())", bundle: .module).font(.subheadline).foregroundStyle(Palette.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reminder")
    }
}
