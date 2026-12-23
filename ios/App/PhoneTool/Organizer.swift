import EventKit
import Foundation
import SubaCore

/// The reminders and the calendar of the iPhone. Every error is a `PhoneProblem`.
actor Organizer: Organizing {
    private let store = EKEventStore()

    /// What an agent can read at once. It is told how many are left out.
    private static let most = 100
    private static let mostNotes = 200

    // MARK: Permission

    /// iOS would ask the user, which it only does for an app on the screen.
    static func isUndecided(_ request: Block.PhoneRequest) -> Bool {
        [.notDetermined, .writeOnly].contains(EKEventStore.authorizationStatus(for: request.entity))
    }

    private func allow(_ entity: EKEntityType) async throws {
        switch EKEventStore.authorizationStatus(for: entity) {
        case .fullAccess: return
        case .notDetermined, .writeOnly:
            let isAllowed = entity == .reminder ? try? await store.requestFullAccessToReminders() : try? await store.requestFullAccessToEvents()
            guard isAllowed == true else { throw PhoneProblem.notAllowed }
        default: throw PhoneProblem.notAllowed
        }
    }

    // MARK: Adding

    func add(_ request: Block.PhoneRequest) async throws -> [String: JSON] {
        try await allow(request.entity)
        let calendar = try calendar(request)
        if request.starts == nil, request.action == .addEvent || !request.start.isEmpty {
            throw PhoneProblem.impossible("`start` is not an ISO date: “\(request.start)”. Nothing was added.")
        }
        do {
            if request.action == .addReminder { try addReminder(request, calendar) } else { try addEvent(request, calendar) }
        } catch {
            throw PhoneProblem.impossible("Nothing was added: \(error.localizedDescription)")
        }
        // For the tests: the worst moment for iOS to stop the app.
        if UserDefaults.standard.bool(forKey: "stopOnceAdded") { exit(0) }
        return Self.told(request, calendar)
    }

    private func addReminder(_ request: Block.PhoneRequest, _ calendar: EKCalendar) throws {
        let reminder = EKReminder(eventStore: store)
        (reminder.title, reminder.calendar) = (request.heading, calendar)
        // The Reminders app shows no place.
        let place = request.place.isEmpty ? "" : String(localized: "Lieu : \(request.place)")
        reminder.notes = [place, request.notes].filter { !$0.isEmpty }.joined(separator: "\n")
        if let due = request.starts {  // a time without its zone would move with the iPhone, and its alarm would not
            reminder.dueDateComponents = Self.clock.dateComponents(due.hasTime ? [.timeZone, .year, .month, .day, .hour, .minute] : [.year, .month, .day], from: due.date)
            if due.hasTime { reminder.addAlarm(EKAlarm(absoluteDate: due.date)) }  // without one, iOS says nothing at that time
        }
        try store.save(reminder, commit: true)
    }

    private func addEvent(_ request: Block.PhoneRequest, _ calendar: EKCalendar) throws {
        guard let start = request.starts, let end = request.ends else { return }
        let event = EKEvent(eventStore: store)
        (event.title, event.calendar) = (request.heading, calendar)
        (event.startDate, event.endDate, event.isAllDay) = (start.date, end.date, !start.hasTime)
        (event.location, event.notes) = (request.place, request.notes)
        try store.save(event, span: .thisEvent, commit: true)
    }

    func added(_ request: Block.PhoneRequest, since: Date) async throws -> [String: JSON]? {
        try await allow(request.entity)
        let calendar = try calendar(request)
        // The clock of the database may be a little behind. Without a date, it is better to think that it is ours.
        func isNew(_ date: Date?) -> Bool { date.map { $0 >= since.addingTimeInterval(-2) } ?? true }
        let isThere: Bool
        if request.action == .addReminder {
            isThere = await reminders(store.predicateForReminders(in: [calendar])).contains {
                $0.title == request.heading && $0.due?.text == request.starts?.text && isNew($0.createdAt)
            }
        } else {
            guard let start = request.starts?.date, let end = request.ends?.date else { return nil }
            let near = store.predicateForEvents(withStart: start.addingTimeInterval(-60), end: end.addingTimeInterval(24 * 3_600), calendars: [calendar])
            isThere = store.events(matching: near).contains { $0.title == request.heading && $0.startDate == start && isNew($0.creationDate) }
        }
        return isThere ? Self.told(request, calendar) : nil
    }

    private static func told(_ request: Block.PhoneRequest, _ calendar: EKCalendar) -> [String: JSON] {
        var told: [String: JSON] = ["list": .string(calendar.title)]
        if let start = request.starts { told[request.action == .addReminder ? "due" : "start"] = .string(start.text) }
        if request.action == .addEvent, let end = request.ends { told["end"] = .string(end.text) }
        return told
    }

    /// The one that the card named, or the default one.
    private func calendar(_ request: Block.PhoneRequest) throws -> EKCalendar {
        let isReminder = request.entity == .reminder
        guard !request.list.isEmpty else {
            let known = isReminder ? store.defaultCalendarForNewReminders() : store.defaultCalendarForNewEvents
            guard let known else { throw PhoneProblem.impossible("This iPhone has no default \(isReminder ? "list" : "calendar").") }
            return known
        }
        return try named(request)
    }

    private func named(_ request: Block.PhoneRequest) throws -> EKCalendar {
        let all = store.calendars(for: request.entity)
        if let known = all.first(where: { $0.title.compare(request.list, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return known
        }
        let what = request.entity == .reminder ? "list" : "calendar"
        throw PhoneProblem.impossible("There is no \(what) “\(request.list)”. Those of the user: \(all.map(\.title).joined(separator: ", ")).")
    }

    // MARK: Reading

    func read(_ request: Block.PhoneRequest) async throws -> [String: JSON] {
        try await allow(request.entity)
        let calendars = try request.list.isEmpty ? nil : [named(request)]
        // A day without a time counts until its end.
        let until = request.ends.map { $0.hasTime ? $0.date : Self.clock.date(byAdding: .day, value: 1, to: $0.date) ?? $0.date }
        return request.action == .listReminders ? await openReminders(from: request.starts?.date, to: until, calendars)
            : events(from: request.starts, to: until, calendars)
    }

    private func openReminders(from start: Date?, to end: Date?, _ lists: [EKCalendar]?) async -> [String: JSON] {
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: start, ending: end, calendars: lists)
        let found = await reminders(predicate).sorted { ($0.due?.date ?? .distantFuture) < ($1.due?.date ?? .distantFuture) }
        return Self.listed("not_done", found.map { Self.told(["title": $0.title, "due": $0.due?.text, "list": $0.list, "notes": $0.notes]) })
    }

    /// The week to come when there is no date.
    private func events(from start: Moment?, to end: Date?, _ calendars: [EKCalendar]?) -> [String: JSON] {
        let from = start ?? Moment(min(Self.clock.startOfDay(for: .now), end ?? .distantFuture), hasTime: false)
        let to = end ?? Self.clock.date(byAdding: .day, value: 7, to: from.date) ?? from.date
        let found = store.events(matching: store.predicateForEvents(withStart: from.date, end: to, calendars: calendars))
            .sorted { $0.compareStartDate(with: $1) == .orderedAscending }
        var told = Self.listed("events", found.map { event in
            Self.told([
                "title": event.title, "start": Moment(event.startDate, hasTime: !event.isAllDay).text,
                "end": Moment(event.endDate, hasTime: !event.isAllDay).text, "calendar": event.calendar.title,
                "place": event.location, "notes": event.notes,
            ])
        })
        told["from"] = .string(from.text)
        // The last day that was read, for the line that the conversation keeps.
        told["to"] = .string(Moment(to == Self.clock.startOfDay(for: to) ? to.addingTimeInterval(-1) : to, hasTime: false).text)
        return told
    }

    private static func told(_ words: [String: String?]) -> JSON {
        .object(words.compactMapValues { text in
            guard let text, !text.isEmpty else { return nil }
            return .string(text.count > mostNotes ? text.prefix(mostNotes) + "…" : text)
        })
    }

    private static func listed(_ name: String, _ all: [JSON]) -> [String: JSON] {
        var result: [String: JSON] = [name: .array(Array(all.prefix(most)))]
        if all.count > most { result["left_out"] = .number(Double(all.count - most)) }
        return result
    }

    private struct Reminder: Sendable {
        var title: String
        var due: Moment?
        var list: String?
        var notes: String?
        var createdAt: Date?

        init(_ reminder: EKReminder) {
            title = reminder.title ?? ""
            due = reminder.dueDateComponents.flatMap { day in Organizer.clock.date(from: day).map { Moment($0, hasTime: day.hour != nil) } }
            (list, notes, createdAt) = (reminder.calendar?.title, reminder.notes, reminder.creationDate)
        }
    }

    private func reminders(_ predicate: NSPredicate) async -> [Reminder] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { @Sendable in continuation.resume(returning: ($0 ?? []).map(Reminder.init)) }
        }
    }

    /// The only calendar that EventKit takes, at the hour of the iPhone.
    private static var clock: Calendar {
        var clock = Calendar(identifier: .gregorian)
        clock.timeZone = .current
        return clock
    }
}

private extension Block.PhoneRequest {
    var entity: EKEntityType { action == .addReminder || action == .listReminders ? .reminder : .event }
}
