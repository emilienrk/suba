import SubaCore
import UIKit
import XCTest

/// The tab Fichiers and the page of an agent, with files that an agent really sent.
final class FilesTests: TrialCase {
    /// So that the files of another test are not taken for ours.
    private let word = String(newID().prefix(6))

    private static let page = """
        <!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body { font: 17px/1.5 -apple-system; padding: 20px } input, button { font: inherit; padding: 10px }</style>
        <h1>Bilan du mois</h1>
        <p><a href="https://example.com/article">Le détail</a></p>
        <p><button onclick="ask()">Me localiser</button></p>
        <p id="camera"></p><p id="place"></p>
        <form onsubmit="event.preventDefault(); suba.reply('Garde ' + copies.value + ' copies')">
        <input id="copies" value="30"> <button>Répondre</button></form>
        <script>
        function ask() {
            const say = (place, words) => () => { place.textContent = words }
            navigator.geolocation.getCurrentPosition(say(place, 'position donnée'), say(place, 'position refusée'))
            const camera = document.getElementById('camera'), refused = say(camera, 'caméra refusée')
            if (!navigator.mediaDevices) return refused()
            navigator.mediaDevices.getUserMedia({ video: true }).then(say(camera, 'caméra donnée'), refused)
        }
        </script></html>
        """

    /// An agent sends a page, a picture and a text in a conversation, then the tab is open.
    private func openTab() async throws {
        let api = try await otherDevice()
        let files = ["Relevé \(word).html", "Carte \(word).png", "Notes \(word).txt"].map { server.folder.appending(path: $0) }
        try Data(Self.page.utf8).write(to: files[0])
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        try picture.write(to: files[1])
        try Data("Trois sauvegardes sur quatre.".utf8).write(to: files[2])
        let media = files.map { "\\nMEDIA:\($0.path(percentEncoded: false))" }.joined()
        _ = try await api.sendIncognito(OutgoingMessage(text: "SAY Voici\(media)"), to: newID())
        var count = 0
        for _ in 0..<100 where count < files.count {
            try await Task.sleep(for: .milliseconds(200))
            count = try await api.files(word).count
        }
        XCTAssertEqual(count, files.count)
        try launchPaired()
        app.tabBars.buttons["Fichiers"].tap()
        XCTAssert(tile("Notes \(word).txt").waitForExistence(timeout: 10))
    }

    private func tile(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'tile' AND label BEGINSWITH %@", name)).firstMatch
    }

    /// In the menu, one after the other.
    private func choose(_ names: String...) {
        for name in ["Options"] + names {
            let button = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, "\(name),")).firstMatch
            XCTAssert(button.waitForExistence(timeout: 5), name)
            button.tap()
        }
    }

    private var tiles: [String] { app.buttons.matching(identifier: "tile").allElementsBoundByIndex.map(\.label) }

    /// What the menu says is still there after a new launch.
    func testTheChoices() async throws {
        try await openTab()
        choose("Liste")
        choose("Trier par", "Taille")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(word)
        try await eventually("sorted by size") { app.buttons.matching(identifier: "tile").count == 3 && tiles.map { $0.prefix(6) } == ["Carte ", "Relevé", "Notes "] }
        XCTAssert(tiles.first?.hasSuffix("ko") == true, "its size: \(tiles)")
        relaunch(page: "suba://files")
        let picture = tile("Carte \(word).png")
        XCTAssert(picture.waitForExistence(timeout: 10) && picture.label.hasSuffix("ko"), picture.label)
        choose("Trier par", "Date")
        try await eventually("its date") { !picture.label.hasSuffix("ko") }
    }

    func testAFolder() async throws {
        try await openTab()
        let folder = app.buttons.matching(NSPredicate(format: "identifier == 'folder-link' AND label BEGINSWITH %@", "Frais \(word)")).firstMatch
        let picture = tile("Carte \(word).png"), notes = tile("Notes \(word).txt"), create = app.buttons["Créer"]
        choose("Nouveau dossier")
        let name = app.alerts.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.buttons["Continuer"].isEnabled)
        name.typeText("Frais \(word)")
        app.alerts.buttons["Continuer"].tap()
        XCTAssert(create.waitForExistence(timeout: 5) && !create.isEnabled, "there is no empty folder")
        picture.tap()
        notes.tap()
        XCTAssert(picture.isSelected && notes.isSelected)
        create.tap()
        XCTAssert(folder.waitForExistence(timeout: 10) && folder.label.contains("2 fichiers"), folder.label)
        XCTAssert(picture.waitForNonExistence(timeout: 5) && tile("Relevé \(word)").exists)
        folder.tap()
        XCTAssert(app.navigationBars["Frais \(word)"].waitForExistence(timeout: 5) && picture.waitForExistence(timeout: 5))
        XCTAssertEqual(tiles.count, 2)
        // One goes out by its own menu, and the other one with a selection: nothing is left of the folder.
        picture.press(forDuration: 1)
        app.buttons["Ranger"].firstMatch.tap()
        app.buttons["Sortir du dossier"].firstMatch.tap()
        XCTAssert(picture.waitForNonExistence(timeout: 10) && notes.exists)
        choose("Sélectionner")
        notes.tap()
        app.buttons["Ranger"].firstMatch.tap()
        app.buttons["Sortir du dossier"].firstMatch.tap()
        XCTAssert(app.navigationBars["Fichiers"].waitForExistence(timeout: 10))
        XCTAssert(picture.waitForExistence(timeout: 10) && notes.waitForExistence(timeout: 5) && folder.waitForNonExistence(timeout: 5))
    }

    func testTheSelection() async throws {
        try await openTab()
        choose("Sélectionner")
        XCTAssert(app.buttons["Partager"].waitForExistence(timeout: 5) && !app.buttons["Partager"].isEnabled)
        tile("Carte \(word).png").tap()
        tile("Notes \(word).txt").tap()
        app.buttons["Partager 2"].tap()
        XCTAssert(app.otherElements["ActivityListView"].waitForExistence(timeout: 15), "the sheet of iOS")
        try shoot("files-share")
    }

    func testTheTab() async throws {
        try await openTab()
        let page = tile("Relevé \(word)"), picture = tile("Carte \(word).png"), notes = tile("Notes \(word).txt")
        XCTAssertEqual(page.label, "Relevé \(word), Page · Assistant")
        choose("Filtrer", "Pages")
        XCTAssert(picture.waitForNonExistence(timeout: 5) && page.exists && !notes.exists)
        choose("Filtrer", "Images")
        XCTAssert(picture.waitForExistence(timeout: 5) && page.waitForNonExistence(timeout: 5))
        app.buttons["filter"].tap()
        XCTAssert(notes.waitForExistence(timeout: 5) && app.buttons["filter"].waitForNonExistence(timeout: 5))
        notes.tap()
        let title = app.navigationBars.matching(NSPredicate(format: "identifier CONTAINS %@", "Notes \(word)")).firstMatch
        XCTAssert(title.waitForExistence(timeout: 10))
        try shoot("files-preview")
        title.buttons.firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Notes \(word)")
        XCTAssert(picture.waitForNonExistence(timeout: 5) && notes.exists)
        search.typeText("zz")
        waitFor("Aucun fichier ne s’appelle « Notes \(word)zz ».")
        try shoot("files-nothing")
    }

    func testAPage() async throws {
        try await openTab()
        let page = tile("Relevé \(word)"), web = app.webViews.firstMatch
        page.tap()
        XCTAssert(web.staticTexts["Bilan du mois"].waitForExistence(timeout: 15))
        try shoot("page")
        web.buttons["Me localiser"].tap()
        XCTAssert(web.staticTexts["caméra refusée"].waitForExistence(timeout: 5))
        XCTAssert(web.staticTexts["position refusée"].waitForExistence(timeout: 5))
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists, "iOS asked the user")
        try shoot("page-refused")
        // A link leaves the page where it is.
        web.links["Le détail"].tap()
        let address = app.buttons["URL"], close = app.buttons.matching(NSPredicate(format: "identifier == 'Fermer'")).firstMatch  // Safari's
        XCTAssert(address.waitForExistence(timeout: 10) && close.waitForExistence(timeout: 5))
        XCTAssert((address.value as? String)?.contains("example.com") == true)
        try shoot("page-link")
        close.tap()
        XCTAssert(address.waitForNonExistence(timeout: 5))
        // The answer waits in the field: nothing left by itself.
        XCTAssert(web.buttons["Répondre"].waitForExistence(timeout: 5))
        web.buttons["Répondre"].tap()
        XCTAssert(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "Garde 30 copies")
        XCTAssert(app.buttons["send"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["Fichiers"].tap()
        XCTAssert(page.waitForExistence(timeout: 5))
        page.tap()
        XCTAssert(web.staticTexts["Bilan du mois"].waitForExistence(timeout: 15))
        app.buttons["Demander une modification"].tap()
        XCTAssert(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "", "a new conversation")
    }
}
