#if DEBUG
import AppKit
import SubaCore
import SwiftUI

/// The windows as they are, glass included, for `screencapture`: each one is named with its number, and stays until its picture is there.
/// It needs the session open, and takes the front of the screen for a minute.
@MainActor
enum PictureTrial {
    static let scenarios: [String: Trial.Scenario] = ["pictures": run]

    private static func show(_ name: String, _ window: NSWindow?) async throws {
        guard let window else { throw Trial.Failure(words: "no window for \(name)") }
        window.makeKeyAndOrderFront(nil)
        try await WindowTrial.pause(0.8)
        print("window \(window.windowNumber) \(name)")
        let picture = Trial.home.appending(path: "\(name).png")
        try await Trial.eventually("no picture of \(name)", 10) { FileManager.default.fileExists(atPath: picture.path(percentEncoded: false)) }
    }

    private static func inBothThemes(_ name: String, _ window: @autoclosure () -> NSWindow?) async throws {
        for (theme, end) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            NSApp.appearance = NSAppearance(named: theme)
            try await show("\(name)-\(end)", window())
        }
    }

    private static func run(_ app: AppModel) async throws {
        let client = try await WindowTrial.fresh(app)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let answer = #"SAY Trois séances suffisent cette semaine :\n\n- **lundi**, dos et biceps ;\n- **mercredi**, jambes ;\n- **vendredi**, un peu de tout.\n\n| Exercice | Séries | Charge |\n|---|---|---:|\n| Squat | 4 × 6 | 110 kg |\n| Tractions | 4 × 8 | poids du corps |\n| Développé couché | 3 × 8 | 72,5 kg |\n\nSi le genou tire encore, remplace le squat par la presse."#
        try await WindowTrial.talk(client, "SAY La sauvegarde a repris à 4 h 12.", "Sauvegardes")
        try await WindowTrial.talk(client, "SAY Trois idées à retenir de cet article.", "Article sur le sommeil", agent: 2)
        try await WindowTrial.talk(client, "SAY Le devis est dans tes fichiers.", "Devis de la cuisine")
        let first = try await WindowTrial.talk(client, answer, "Programme de la semaine", agent: 1)
        client.change([first], ConversationChanges(pinned: true))
        for (name, text) in [("Devis.md", "# Devis"), ("Menu de la semaine.html", "<h1>Menu</h1>"), ("Notes.txt", "Notes")] {
            try await WindowTrial.talk(client, "WRITE \(name) \(text)")
        }
        app.router.discussions = [.init(id: first)]
        try await WindowTrial.pause(1.5)
        try await inBothThemes("conversation", WindowTrial.window)
        WindowTrial.resize(1_500, 900)
        try await inBothThemes("wide", WindowTrial.window)
        WindowTrial.resize(760, 600)
        try await inBothThemes("narrow", WindowTrial.window)
        WindowTrial.resize(1_080)

        func list(_ view: NSView?) -> RowList? { (view as? RowList) ?? view?.subviews.lazy.compactMap(list).first }
        let model = (list(WindowTrial.window?.contentView)?.nextResponder as? MessageListController)?.model
        model?.isDetailed = true
        try await inBothThemes("details", WindowTrial.window)
        model?.isDetailed = false
        model?.draft.text = "/"
        try await inBothThemes("commands", WindowTrial.window)
        model?.draft.text = ""

        app.router.tab = .tasks
        try await inBothThemes("tasks", WindowTrial.window)
        app.router.tab = .files
        try await WindowTrial.pause(1)
        try await inBothThemes("files", WindowTrial.window)
        app.router.tab = .discussions
        app.router.discussions = [.init(id: newID(), agent: client.agents[0].id)]
        try await inBothThemes("new", WindowTrial.window)
        app.router.discussions = [.init(id: newID(), agent: client.agents[0].id, isIncognito: true)]
        try await inBothThemes("incognito", WindowTrial.window)
        app.router.discussions = []

        func settings() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true && $0.isVisible } }
        for (name, page) in [("settings-agent", SettingsPage.agent(client.agents[1].id)), ("settings-application", .application), ("settings-usage", .usage), ("settings-server", .server)] {
            app.router.open(page)
            try await WindowTrial.pause(1)
            try await inBothThemes(name, settings())
        }
        NSApp.appearance = nil
    }
}
#endif
