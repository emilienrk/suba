import Foundation
import Testing
@testable import SubaCore

@Suite struct ScheduleTests {
    private static let french = Locale(identifier: "fr_FR")
    private static let paris = TimeZone(identifier: "Europe/Paris")!

    @Test(arguments: [
        ("@ondemand", "À la demande"),
        ("0 8 * * *", "Tous les jours à 8 h"),
        ("30 8,18 * * *", "Tous les jours à 8 h 30 et 18 h 30"),
        ("@daily", "Tous les jours à 0 h"),
        ("0 19 * * 0", "Dimanche à 19 h"),
        ("0 19 * * sun", "Dimanche à 19 h"),
        ("5 9 * * 1,4", "Lundi et jeudi à 9 h 05"),
        ("0 9 * * MON-FRI", "Du lundi au vendredi à 9 h"),
        ("0 9 * * fri-sun", "Vendredi, samedi et dimanche à 9 h"),
        ("0 10 * * 6,7", "Le week-end à 10 h"),
        ("0 */6 * * *", "Toutes les 6 h"),
        ("0 0,6,12,18 * * *", "Toutes les 6 h"),
        ("30 */6 * * *", "Toutes les 6 h, à la minute 30"),
        ("0 * * * *", "Toutes les heures"),
        ("@hourly", "Toutes les heures"),
        ("15 * * * 1-5", "Du lundi au vendredi, toutes les heures, à la minute 15"),
        ("0 9-17 * * 1-5", "Du lundi au vendredi, toutes les heures de 9 h à 17 h"),
        ("*/15 * * * *", "Toutes les 15 min"),
        ("0 8 1 * *", "Le 1er du mois à 8 h"),
        ("0 8 1,15 * *", "Le 1er et le 15 du mois à 8 h"),
        ("0 8 1 1 *", "Horaire cron « 0 8 1 1 * »"),
        ("0 8 1-7 * 1", "Horaire cron « 0 8 1-7 * 1 »"),
        ("pas un horaire", "Horaire cron « pas un horaire »"),
        ("0 25 * * *", "Horaire cron « 0 25 * * * »"),
    ])
    func words(text: String, words: String) {
        #expect(Schedule(text).words(locale: Self.french) == words)
    }

    /// Read again, what the screen writes is the same.
    @Test(arguments: ["0 8 * * *", "0 8,18 * * *", "5 9 * * 1,4", "0 */6 * * *", "15 * * * *", "0 9-17 * * 1,2,3,4,5", "*/15 * * * *", "0 8 1,15 * *", "0 8 1 1 *"])
    func text(text: String) {
        #expect(Schedule(text).text == text)
    }

    @Test func dates() throws {
        let christmas = try Date("2026-12-25T18:05:00+01:00", strategy: .iso8601)
        for text in ["2026-12-25T18:05", "2026-12-25 18:05:00", "2026-12-25T17:05:00Z", "2026-12-25T18:05:00.000+01:00"] {
            #expect(Schedule(text, zone: Self.paris) == .once(christmas), "\(text)")
        }
        #expect(Schedule(Schedule.once(christmas).text) == .once(christmas))
        #expect(Schedule("2026-12-25", zone: Self.paris) == .once(try Date("2026-12-24T23:00:00Z", strategy: .iso8601)))
    }

    @Test func moments() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.paris
        let now = try Date("2026-12-23T14:00:00+01:00", strategy: .iso8601)  // a Wednesday
        func words(_ text: String) throws -> String {
            try Date(text, strategy: .iso8601).moment(from: now, calendar: calendar, locale: Self.french)
        }
        #expect(try words("2026-12-23T17:00:00+01:00") == "à 17 h")
        #expect(try words("2026-12-23T06:05:00+01:00") == "à 6 h 05")
        #expect(try words("2026-12-24T00:30:00+01:00") == "demain à 0 h 30")
        #expect(try words("2026-12-22T23:59:00+01:00") == "hier à 23 h 59")
        #expect(try words("2026-12-20T19:00:00+01:00") == "dimanche à 19 h")
        #expect(try words("2027-01-01T08:00:00+01:00") == "le 1er janvier")
        #expect(try words("2030-01-01T00:00:00+01:00") == "le 1er janvier 2030")
        func brief(_ text: String) throws -> String {
            try Date(text, strategy: .iso8601).briefMoment(from: now, calendar: calendar, locale: Self.french)
        }
        #expect(try brief("2026-12-23T17:05:00+01:00") == "17 h 05" && brief("2026-12-24T13:00:00+01:00") == "13 h")
        #expect(try brief("2026-12-24T15:00:00+01:00") == "jeu." && brief("2026-12-30T15:00:00+01:00") == "30 déc.")
        #expect(try brief("2026-12-22T17:00:00+01:00") == "17 h" && brief("2026-12-21T17:00:00+01:00") == "lun.")
    }

    @Test func theForm() {
        func form(_ text: String) -> ScheduleForm { ScheduleForm(text) }
        var manual = form("@ondemand")
        #expect(manual.kind == .onDemand && manual.cron.isEmpty && manual.isComplete)
        manual.kind = .daily
        #expect(manual.schedule.text == "0 8 * * *")
        manual.kind = .onDemand
        #expect(manual.schedule.text == "@ondemand")
        #expect(form("5 9 * * 1,4").kind == .weekly && form("5 9 * * 1,4").weekdays == [1, 4] && form("5 9 * * 1,4").time == .init(9, 5))
        #expect(form("0 8 15 * *").kind == .monthly && form("0 8 15 * *").day == 15 && form("0 */6 * * *").kind == .hourly)
        #expect(form("2030-01-01T08:00").kind == .once && form("2030-01-01T08:00").cron.isEmpty)
        for text in ["0 8,18 * * *", "0 8 1,15 * *", "0 9-17 * * *", "0 8 1 1 *"] {
            #expect(form(text).kind == .cron && form(text).schedule.text == text)
        }
        for text in ["0 8 * * *", "5 9 * * 1,4", "0 8 15 * *", "0 */6 * * *"] { #expect(form(text).schedule.text == text) }
        var weekly = form("0 8 * * *")
        (weekly.kind, weekly.weekdays) = (.weekly, [])
        #expect(!weekly.isComplete)
        weekly.weekdays = Set(0...6)
        #expect(weekly.isComplete && weekly.schedule.text == "0 8 * * *")
        var past = form("2020-01-01T08:00")
        #expect(!past.isComplete)
        past.date = .now.addingTimeInterval(60)
        #expect(past.isComplete)
    }
}
