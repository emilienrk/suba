import SubaCore
import SubaUI
import SwiftUI

/// Another time for a task.
struct ScheduleSheet: View {
    let task: ScheduledTask
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var form: ScheduleForm
    @State private var errand = Errand()

    private static let hours = [1, 2, 3, 4, 6, 8, 12]

    init(task: ScheduledTask) {
        self.task = task
        _form = State(initialValue: ScheduleForm(task.schedule))
    }

    var body: some View {
        NavigationStack {
            SettingsForm {
                Section {
                    Picker("Quand", selection: $form.kind) { ForEach(ScheduleForm.Kind.allCases, id: \.self) { Text($0.name).tag($0) } }
                    switch form.kind {
                    case .once: DatePicker("Date", selection: $form.date, in: Date.now...)
                    case .daily: time
                    case .weekly:
                        weekdays
                        time
                    case .monthly:
                        Picker("Jour du mois", selection: $form.day) { ForEach(1...31, id: \.self) { Text($0, format: .number).tag($0) } }
                        time
                    case .hourly:
                        Picker("Toutes les", selection: $form.every) { ForEach(Self.hours, id: \.self) { Text("\($0) h").tag($0) } }
                    case .cron:
                        TextField("0 8 * * 1-5", text: $form.cron).font(.body.monospaced()).keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityIdentifier("cron")
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if form.isComplete { Text(form.schedule.words()).foregroundStyle(Palette.text).accessibilityIdentifier("words") }
                        switch form.kind {
                        case .once: EmptyView()
                        case .cron: Text("Minute, heure, jour, mois et jour de la semaine, à l’heure du serveur.").foregroundStyle(Palette.muted)
                        case .monthly where form.day > 28: Text("Les mois plus courts sont sautés. À l’heure du serveur.").foregroundStyle(Palette.muted)
                        default: Text("À l’heure du serveur.").foregroundStyle(Palette.muted)
                        }
                    }
                }
            }
            .navigationTitle("Horaire")
            .navigationSubtitle(task.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if errand.isRunning { ProgressView() } else { Button("Enregistrer", action: save).disabled(!form.isComplete) }
                }
            }
        }
        .alert(errand)
    }

    private var time: some View {
        DatePicker("Heure", selection: Binding {
            Calendar.current.date(bySettingHour: form.time.hour, minute: form.time.minute, second: 0, of: .now) ?? .now
        } set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            form.time = .init(parts.hour ?? 0, parts.minute ?? 0)
        }, displayedComponents: .hourAndMinute)
    }

    /// From Monday, as the week goes here.
    private var weekdays: some View {
        ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
            Button {
                if form.weekdays.contains(day) { form.weekdays.remove(day) } else { form.weekdays.insert(day) }
            } label: {
                HStack {
                    Text(Calendar.current.weekdaySymbols[day].capitalizedFirst)
                    Spacer()
                    if form.weekdays.contains(day) { Image(systemName: "checkmark").foregroundStyle(Palette.link).accessibilityHidden(true) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(form.weekdays.contains(day) ? .isSelected : [])
        }
    }

    private func save() {
        var changes = TaskChanges()
        changes.schedule = form.schedule.text
        errand.run([.invalid: String(localized: "Le serveur ne comprend pas cet horaire, ou il est déjà passé.")]) { [changes] in
            try await client.api.changeTask(task.id, changes)
            dismiss()
        }
    }
}

extension ScheduleForm.Kind {
    fileprivate var name: LocalizedStringKey {
        switch self {
        case .once: "Une seule fois"
        case .daily: "Tous les jours"
        case .weekly: "Chaque semaine"
        case .monthly: "Chaque mois"
        case .hourly: "Plusieurs fois par jour"
        case .cron: "Autre (cron)"
        }
    }
}
