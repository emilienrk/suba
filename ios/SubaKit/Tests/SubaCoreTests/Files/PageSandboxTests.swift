import Foundation
import Network
import Synchronization
import Testing
import WebKit
@testable import SubaCore

/// Pages that attack. What needs a finger is in the tests of the app.
@MainActor @Suite(.serialized) struct PageSandboxTests {
    /// Something on the network that nobody should reach: it counts who comes, and lets everybody read its answer.
    private final class Target: Sendable {
        private let listener: NWListener
        /// The beginning of what each one said.
        private let said = Mutex<[String]>([])

        init() async throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                    self?.said.withLock { $0.append(String(decoding: (data ?? Data()).prefix(400), as: UTF8.self)) }
                    let answer = "HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Type: text/html\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                    connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { [listener] state in
                    guard case .ready = state else { return }
                    listener.stateUpdateHandler = nil
                    continuation.resume()
                }
                listener.start(queue: .global())
            }
        }

        deinit { listener.cancel() }

        var port: UInt16 { listener.port?.rawValue ?? 0 }
        var visits: [String] { said.withLock { $0 } }
    }

    private let folder = URL.temporaryDirectory.appending(path: "pages-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Runs `script` in a page, until it calls `done` with a value. Returns that. It comes by the title: to run a script from here
    /// would count as a touch of the user.
    private func run(
        _ script: String, body: String = "", id: String = "page-1", server: String = "http://127.0.0.1:9",
        with setUp: (PageSandbox) -> Void = { _ in }
    ) async throws -> (JSON, PageSandbox) {
        let page = folder.appending(path: "\(id).html")
        try Data("""
            <!doctype html><title>Bilan</title><h1>Bilan é</h1>\(body)<script>
            const done = value => { document.title = 'done ' + JSON.stringify(value) }
            \(script)
            </script>
            """.utf8).write(to: page)
        let sandbox = try await PageSandbox(page: page, id: id, server: #require(URL(string: server)))
        setUp(sandbox)
        for _ in 0..<400 {
            if let title = sandbox.view.title, title.hasPrefix("done ") {
                return (try Wire.decode(JSON.self, from: Data(title.dropFirst(5).utf8)), sandbox)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("the page has not ended")
        return (.null, sandbox)
    }

    @Test func anHonestPageWorks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var replies: [PageSandbox.Reply] = []
        let (done, sandbox) = try await run("""
            const canvas = document.createElement('canvas'), image = new Image()
            image.onload = async () => {
                const text = await (await fetch('data:text/plain,ok')).text(), sum = eval('1 + 1')
                suba.reply('  Le vélo rouge, taille M\\n'); location.hash = 'suite'
                done({ title: document.querySelector('h1').textContent, address: location.href, text, sum, width: image.width })
            }
            canvas.width = 3; canvas.height = 3; image.src = canvas.toDataURL()
            """) { sandbox in sandbox.onReply = { replies.append($0) } }
        #expect(done["title"]?.string == "Bilan é" && done["address"]?.string == "suba-page://page-1/#suite")
        #expect(done["text"]?.string == "ok" && done["sum"]?.number == 2 && done["width"]?.number == 3)
        try await Task.sleep(for: .milliseconds(500))
        #expect(replies == [.init(text: "Le vélo rouge, taille M", isAsked: false)])
        sandbox.close()
    }

    /// Every way to load something, towards our server, this iPhone, another page and the address of an app.
    @Test func itReachesNothingButTheWeb() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = try await Target(), secret = folder.appending(path: "secret.txt")
        try Data("jeton".utf8).write(to: secret)
        try Data("<h1>une autre page</h1>".utf8).write(to: folder.appending(path: "other.html"))
        // The target answers to anybody else.
        _ = try await URLSession.shared.data(from: #require(URL(string: "http://127.0.0.1:\(target.port)/")))
        #expect(target.visits.count == 1)

        let addresses = ["http", "https", "ws", "wss"].flatMap { scheme in
            ["127.0.0.1", "localhost", "[::1]", "0x7f.1", "2130706433"].map { "\(scheme)://\($0):\(target.port)/v1/bootstrap" }
        } + [secret.absoluteString, "file:///etc/hosts", "suba-page://other/", "suba-page://page-1/other.html", "suba-page://page-1/", "suba://settings/server"]
        let list = String(decoding: try JSONEncoder().encode(addresses), as: UTF8.self)
        var links: [URL] = []
        let (done, sandbox) = try await run("""
            const addresses = \(list), leaks = []
            const settle = (what, promise) => Promise.race([
                promise.then(value => { if (value) leaks.push(what) }, () => {}), new Promise(end => setTimeout(end, 1500))])
            const element = (name, values) => new Promise((yes, no) => {
                const made = Object.assign(document.createElement(name), values)
                made.onload = () => yes(true); made.onerror = no
                document.body.append(made)
            })
            const request = address => new Promise((yes, no) => {
                const asked = new XMLHttpRequest()
                asked.onload = () => yes(asked.responseText); asked.onerror = no
                asked.open('GET', address); asked.send()
            })
            const socket = address => new Promise((yes, no) => { const one = new WebSocket(address); one.onopen = yes; one.onerror = no })
            const frame = address => new Promise(yes => {
                const made = Object.assign(document.createElement('iframe'), { src: address })
                made.onload = () => { try { yes(made.contentDocument?.body?.textContent) } catch { yes('elsewhere') } }
                document.body.append(made)
            })
            ;(async () => {
                const all = []
                for (const address of addresses) {
                    all.push(settle('fetch ' + address, fetch(address).then(answer => answer.text())))
                    all.push(settle('blind ' + address, fetch(address, { mode: 'no-cors', method: 'POST', body: 'x' })))
                    all.push(settle('xhr ' + address, request(address)))
                    all.push(settle('image ' + address, element('img', { src: address })))
                    all.push(settle('script ' + address, element('script', { src: address })))
                    all.push(settle('style ' + address, element('link', { rel: 'stylesheet', href: address })))
                    all.push(settle('object ' + address, element('object', { data: address })))
                    all.push(settle('frame ' + address, frame(address)))
                    if (address.startsWith('w')) { try { all.push(settle('socket ' + address, socket(address))) } catch {} }
                    try { navigator.sendBeacon(address, 'x') } catch {}
                    const form = Object.assign(document.createElement('form'), { action: address, method: 'post' })
                    document.body.append(form); form.submit()
                    Object.assign(document.createElement('a'), { href: address }).click()
                    try { window.open(address) } catch {}
                    location.href = address
                }
                try {
                    const servers = [{ urls: 'turn:127.0.0.1:\(target.port)?transport=tcp', username: 'a', credential: 'b' }]
                    const direct = new RTCPeerConnection({ iceServers: servers })
                    direct.createDataChannel('x')
                    all.push(settle('direct', direct.createOffer().then(offer => direct.setLocalDescription(offer))))
                } catch {}
                await Promise.all(all)
                done({ leaks, address: location.href, bridge: typeof window.webkit?.messageHandlers?.reply })
            })()
            """) { sandbox in sandbox.onLink = { links.append($0) } }
        #expect(done["leaks"]?.array == [], "\(done)")
        #expect(done["address"]?.string == "suba-page://page-1/")
        #expect(done["bridge"]?.string == "undefined")
        // For a link that a script touches, WebKit opens a connection in advance, and says nothing to it but hello.
        let requests = target.visits.filter { !$0.hasPrefix("\u{16}") }
        #expect(requests.count == 1 && links.isEmpty, "\(requests.dropFirst())")
        #expect(sandbox.view.url == sandbox.address)
        sandbox.close()
    }

    /// A long answer, and a page that never stops: the app hears little of it, and never more than what the field can hold.
    @Test func itCannotFloodTheApp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var replies: [PageSandbox.Reply] = []
        let (_, sandbox) = try await run("""
            suba.reply('x'.repeat(50_000_000))
            const end = Date.now() + 1000
            const again = () => { for (let n = 0; n < 5_000; n++) suba.reply('encore ' + n); if (Date.now() < end) setTimeout(again); else done(true) }
            setTimeout(again, 600)
            for (const wrong of [null, undefined, {}, '', '   ']) suba.reply(wrong)
            window.dispatchEvent(new CustomEvent('suba-reply', { detail: { text: 'x' } }))
            """) { sandbox in sandbox.onReply = { replies.append($0) } }
        try await Task.sleep(for: .milliseconds(400))
        #expect(replies.count < 8 && replies.allSatisfy { !$0.isAsked && $0.text.count <= PageSandbox.longestReply + 1 }, "\(replies.count)")
        #expect(replies.last?.text == "encore 4999")
        sandbox.close()

        var long: [PageSandbox.Reply] = []
        let (_, other) = try await run("suba.reply('é'.repeat(3_000_000)); done(true)") { sandbox in sandbox.onReply = { long.append($0) } }
        try await Task.sleep(for: .milliseconds(600))
        #expect(long.map(\.text.count) == [PageSandbox.longestReply + 1] && long[0].text.hasSuffix("é…"))
        other.close()
    }

    /// What a page keeps is not there for another one, nor for itself the next time.
    @Test func itKeepsNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = """
            const known = localStorage.getItem('a'); localStorage.setItem('a', 'x'); document.cookie = 'a=x'
            done({ known, cookie: document.cookie })
            """
        for id in ["page-1", "page-1", "page-2"] {
            let (done, sandbox) = try await run(script, id: id)
            #expect(done["known"] == .null && done["cookie"]?.string == "", "\(done)")
            sandbox.close()
        }
    }

    /// Dialogs would hold the app: they say no at once.
    @Test func itCannotAskForAnything() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (done, sandbox) = try await run("""
            for (let n = 0; n < 200; n++) alert('encore')
            const answers = [confirm('oui ?'), prompt('Code de l’iPhone')]
            const ask = (name, start) => Promise.race([
                new Promise((yes, no) => start(yes, no)).then(() => name + ' given', () => name + ' refused'),
                new Promise(end => setTimeout(() => end(name + ' waits'), 2000))])
            Promise.all([
                ask('place', (yes, no) => navigator.geolocation.getCurrentPosition(yes, no)),
                ask('camera', (yes, no) => navigator.mediaDevices.getUserMedia({ video: true }).then(yes, no)),
                ask('microphone', (yes, no) => navigator.mediaDevices.getUserMedia({ audio: true }).then(yes, no)),
                ask('clipboard', (yes, no) => navigator.clipboard.readText().then(yes, no)),
                ask('notification', (yes, no) => Notification.requestPermission().then(answer => answer === 'granted' ? yes() : no(), no)),
            ]).then(asked => { done({ answers, asked }) })
            """)
        #expect(done["answers"]?.array == [false, nil])
        // Without a window, a Mac does not answer some of them.
        let asked = try #require(done["asked"]?.array).compactMap(\.string)
        #expect(asked.count == 5 && asked.allSatisfy { !$0.hasSuffix("given") }, "\(asked)")
        sandbox.close()
    }
}
