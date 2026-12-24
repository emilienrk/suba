import CryptoKit
import Foundation
import GRDB
import SubaTesting
import Testing
@testable import SubaCore

/// Testing has one of its own.
typealias Attachment = SubaCore.Attachment

/// The files, against the real server.
@MainActor @Suite(.serialized) struct UploadsTests {
    private let folder = URL.temporaryDirectory.appending(path: "files-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// `folder` is the one of the app: the same one is the same iPhone.
    private func client(_ credentials: Credentials, shared: SharedFolder? = nil) throws -> Client {
        let app = folder.appending(path: "app")
        return try Client(api: API(credentials, shelf: .none), store: Store(folder: app), folder: app, shared: shared, background: .default)
    }

    /// Of bytes that nothing can guess, a megabyte at a time.
    private func file(_ name: String, size: Int) throws -> Attachment {
        let id = newID(), place = FilePlace(id, in: folder.appending(path: "drafts"))
        try place.make()
        let url = place.content(name)
        try Data().write(to: url)
        let output = try FileHandle(forWritingTo: url)
        var left = size
        while left > 0 {
            var bytes = Data(count: min(left, 1 << 20))
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            try output.write(contentsOf: bytes)
            left -= bytes.count
        }
        try output.close()
        return Attachment(file: NewFile(id: id, name: name, size: size, kind: .document, mime: "application/octet-stream"), url: url)
    }

    private func digest(_ url: URL) throws -> SHA256Digest {
        let input = try FileHandle(forReadingFrom: url)
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let bytes = try input.read(upToCount: 1 << 20), !bytes.isEmpty else { return false }
            hash.update(data: bytes)
            return true
        }) {}
        return hash.finalize()
    }

    private func received(_ server: TrialServer, _ attachment: Attachment) -> URL {
        server.folder.appending(path: "suba/files/\(attachment.id)/\(attachment.file.name)")
    }

    /// What this process takes, in bytes.
    private func memory() -> Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    /// 200 MB, a network that breaks all the time, and an app that dies twice on the way.
    @Test func aBigFileArrivesWhole() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let credentials = try await pair(server, port: proxy.port), conversation = newID()
        let video = try file("Vacances.mov", size: 200 << 20), expected = try digest(video.url)
        var client = try client(credentials), before = memory(), most = 0
        var cuts = 0
        let cutting = Task {
            while !Task.isCancelled {
                // Then long enough to end: a part that is cut each time never arrives.
                try await Task.sleep(for: .milliseconds(cuts < 40 ? .random(in: 5...50) : 3_000))
                proxy.cut()
                (cuts, most) = (cuts + 1, max(most, memory()))
            }
        }
        client.resume()
        try client.send(OutgoingMessage(id: "m", text: "SAY vu"), with: [video], to: conversation)
        try? FileManager.default.removeItem(at: video.url)  // the app has its own copy
        before = memory()
        for _ in 0..<2 {
            let start = try await missing(server, video) ?? 13
            try await until("a few parts arrive", seconds: 60) { try await missing(server, video) ?? 13 <= start - 3 }
            await client.close()
            client = try self.client(credentials)
            client.resume()
        }
        try await until("it is there", seconds: 180) { received(server, video).exists }
        cutting.cancel()
        #expect(try digest(received(server, video)) == expected)
        print("memory: \(before >> 20) MB before, \(most >> 20) MB at most, with \(cuts) cuts and \(proxy.accepted) connections")
        #expect(most - before < 100 << 20 && cuts > 10)  // most of it is the proxy's
        try await answered(client, conversation, seconds: 45)
        // Nothing is left to send, and it opens without a download.
        try await until("it is put away", seconds: 45) { try client.store.uploads().isEmpty }
        let file = try #require(try client.store.messages(["m"]).first?.files.first)
        #expect(await client.files.local(file)?.lastPathComponent == "Vacances.mov")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "app/Outgoing/Files").path()).isEmpty)
        // Nor of what is deleted.
        try await client.api.deleteConversations([conversation])
        try await until("its copy is erased", seconds: 45) { await client.files.local(file) == nil }
        await client.close()
    }

    private func answered(_ client: Client, _ conversation: String, seconds: Double = 20) async throws {
        try await until("the agent answers", seconds: seconds) {
            try client.store.messages(client.store.thread(conversation).messages.map(\.id)).contains { $0.role == .agent && $0.status == .done }
        }
    }

    private func isLeaving(_ attachment: Attachment) -> Bool {
        folder.appending(path: "app/Outgoing/Files/\(attachment.id)").exists
    }

    /// Several small files, and one of nothing at all. The app is not on the screen: iOS woke it up for the message.
    @Test func theyFollowTheirMessageInTheBackground() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, client = try client(await pair(server)), conversation = newID()
        let files = try (0..<5).map { try file("Photo \($0).jpg", size: $0 * 70_000) }
        client.resume()
        try await until("the first connection") { client.isConnected }
        await client.pause()
        try client.send(OutgoingMessage(text: ""), with: files, to: conversation)
        client.resume()
        await client.pause()
        try await until("they leave") { files.allSatisfy { received(server, $0).exists } }
        for file in files { #expect(try digest(received(server, file)) == digest(file.url)) }
        try await until("they are put away") { try client.store.uploads().isEmpty }
        client.resume()
        try await answered(client, conversation)
        await client.close()
    }

    /// While a message waits here, then while its files leave.
    /// The app dies after the note has left, and before it is discarded: it is sent again at the next launch.
    @Test func aVoiceNoteThatIsSentTwice() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), credentials = try await pair(launched.server), client = try client(credentials)
        client.resume()
        try await until("the agents") { !client.agents.isEmpty }
        let attachment = try file("Vocal.aac", size: 5_000), conversation = newID()
        var new = attachment.file
        (new.kind, new.mime, new.info) = (.voice, "audio/aac", File.Info(seconds: 2, waveform: [0.1, 0.9], transcript: "SAY bien reçu"))
        let note = VoiceNote(conversation: conversation, url: attachment.url, file: new)
        try client.store.keep(draft: "à finir", of: conversation)
        try client.send(note)
        #expect(try client.store.draft(conversation) == "à finir")

        let api = API(credentials, shelf: .none)
        try await until("the sound on the server") { try await api.messages(conversation, around: 1).first?.files.first?.complete == true }
        try client.send(note)
        try await until("the outbox to be empty") { try client.store.thread(conversation).pending.isEmpty }
        let said = try await api.messages(conversation, around: 1).filter { $0.role == .user }
        #expect(said.map(\.id) == [note.file.id])
        #expect(said.first?.files.map(\.info.transcript) == ["SAY bien reçu"])
        let kept = try #require(said.first?.files.first)
        #expect(await client.files.local(kept) != nil)
    }

    @Test func aMessageThatIsTakenBack() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let client = try client(await pair(server, port: proxy.port)), conversation = newID()
        let here = try file("ici.bin", size: 1_000), there = try file("là.bin", size: 60 << 20)
        try client.send(OutgoingMessage(id: "here", text: ""), with: [here], to: conversation)
        #expect(isLeaving(here) && client.files.transfer(here.id).state == .waiting)
        try await client.takeBack("here")
        try await until("nothing waits") { client.files.transfer(here.id).state == .idle }
        #expect(try !isLeaving(here) && client.store.uploads().isEmpty && client.store.conversation(conversation) == nil)

        client.resume()
        try client.send(OutgoingMessage(id: "there", text: ""), with: [there], to: conversation)
        try await until("it is known") { try await missing(server, there) != nil }
        proxy.stall(true)
        try await until("its message is known here") { try client.store.outboxItem("there") == nil || proxy.accepted > 40 }
        proxy.stall(false)
        proxy.cut()
        try await until("it is taken back") { (try? await client.takeBack("there")) != nil }
        #expect(try !isLeaving(there) && client.store.uploads().isEmpty)
        #expect(try await missing(server, there) == nil)
        try await until("the conversation is empty") { try client.store.thread(conversation).messages.isEmpty }
        await client.close()
    }

    /// Another device erases the message: nothing goes on in vain.
    @Test func aMessageErasedElsewhere() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let client = try client(await pair(server, port: proxy.port)), other = API(try await pair(server), shelf: .none)
        let video = try file("a.mov", size: 40 << 20)
        proxy.cutUploads(after: 1 << 20)  // no part arrives: with all of them, the turn would start and the message would stay
        client.resume()
        try client.send(OutgoingMessage(id: "m", text: ""), with: [video], to: "c")
        try await until("it is known") { try await missing(server, video) != nil }
        proxy.close()
        try await other.deleteMessage("m")
        proxy.cutUploads(after: nil)
        try await proxy.open()
        try await until("it is forgotten", seconds: 45) { try !isLeaving(video) && client.store.uploads().isEmpty }
        #expect(try client.store.waitingConversations().isEmpty)
        await client.close()
    }

    /// Something else erased it from this iPhone: it is said, and does not go on for ever.
    @Test func aFileThatDisappears() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, client = try client(await pair(server)), lost = try file("a.bin", size: 100)
        try client.send(OutgoingMessage(id: "m", text: ""), with: [lost], to: "c")
        try FileManager.default.removeItem(at: folder.appending(path: "app/Outgoing/Files/\(lost.id)/a.bin"))
        client.resume()
        try await until("it is said") { client.files.transfer(lost.id).state == .failed(.gone) }
        try await client.takeBack("m")
        #expect(try await missing(server, lost) == nil)
        await client.close()
    }

    private func run(_ words: String...) throws {
        let process = Process()
        (process.executableURL, process.arguments, process.standardOutput) = (URL(filePath: words[0]), Array(words.dropFirst()), nil)
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    /// Room for the file and one of its parts, but not for all of them: they leave one after the other. Then no room at all.
    @Test func anIPhoneThatIsFull() async throws {
        let image = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).dmg")
        try run("/usr/bin/hdiutil", "create", "-quiet", "-size", "72m", "-fs", "APFS", "-volname", "Suba", image.path())
        try run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", folder.path(), image.path())
        defer {
            try? run("/usr/bin/hdiutil", "detach", "-quiet", "-force", folder.path())
            for url in [image, folder] { try? FileManager.default.removeItem(at: url) }
        }
        let launched = try await launch(), server = launched.server, client = try client(await pair(server))
        let video = try file("vidéo.mov", size: 45 << 20), expected = try digest(video.url)
        try client.send(OutgoingMessage(id: "m", text: ""), with: [video], to: "c")
        client.resume()
        try await until("it is there", seconds: 30) { received(server, video).exists }
        #expect(try digest(received(server, video)) == expected)
        try await until("it is put away") { try client.store.uploads().isEmpty }

        // The rest of the disk is taken: the message is not written by halves.
        let output = try FileHandle(forWritingTo: { try Data().write(to: $0); return $0 }(folder.appending(path: "autre")))
        while (try? output.write(contentsOf: Data(count: 1 << 18))) != nil {}
        let photo = folder.appending(path: "drafts/photo.jpg"), elsewhere = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try Data(count: 5 << 20).write(to: elsewhere)
        let new = NewFile(name: photo.lastPathComponent, size: 5 << 20, kind: .image, mime: "image/jpeg")
        #expect(throws: FileProblem.noRoom) { try client.send(OutgoingMessage(id: "n", text: ""), with: [Attachment(file: new, url: elsewhere)], to: "c") }
        #expect(try client.store.outboxItem("n") == nil && client.store.uploads().isEmpty)
        await #expect(throws: FileProblem.noRoom) { try await Preparation.prepare(elsewhere, original: true, in: folder.appending(path: "drafts")) }
        await client.close()
    }

    /// Of what a message would have sent, had it been written: it is erased at the next launch. Nothing else is.
    @Test func whatNoMessageHas() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let nowhere = Credentials(pairing: Pairing(url: URL(string: "http://127.0.0.1:9")!, headers: [:], device: "d"), key: DeviceKey())
        var client = try client(nowhere)
        let kept = try file("a.bin", size: 100), lost = try file("b.bin", size: 100)
        try client.send(OutgoingMessage(id: "m", text: ""), with: [kept], to: "c")
        try client.uploads.keep([lost])
        await client.close()
        client = try self.client(nowhere)
        #expect(isLeaving(kept) && !isLeaving(lost))
        await client.close()
    }

    @Test func whatNobodyWillSend() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), credentials = try await pair(launched.server)
        var client = try client(credentials)
        client.resume()
        for conversation in ["kept", "deleted"] {
            try client.send(OutgoingMessage(text: "SAY oui"), to: conversation)
            try await answered(client, conversation)
        }
        func attach(_ conversation: String) async throws {
            let drafts = client.attachmentDrafts(conversation)
            try drafts.keep(.ready(try await Preparation.prepare(try file("a.txt", size: 10).url, in: drafts.folder)))
        }
        for conversation in ["kept", "deleted", "never begun"] { try await attach(conversation) }
        try await client.api.deleteConversations(["deleted"])
        try await until("it is deleted here too") { try client.store.conversation("deleted") == nil }
        await client.close()

        client = try self.client(credentials)
        try await attach("on the screen")
        #expect(client.attachmentDrafts("never begun").waiting().count == 1, "nothing is erased before the server is there")
        client.resume()
        try await until("they are erased") { !client.attachmentDrafts("never begun").folder.exists && !client.attachmentDrafts("deleted").folder.exists }
        #expect(client.attachmentDrafts("kept").waiting().count == 1 && client.attachmentDrafts("on the screen").waiting().count == 1)
        await client.close()
    }

    @Test func nothingIsLeftOfAnIncognitoFile() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, client = try client(await pair(server)), conversation = newID()
        client.resume()
        try await until("the first connection") { client.isConnected }
        try await client.openIncognito(conversation, .init(agent: "assistant"))
        let photo = try file("très secret.bin", size: 20 << 20)
        try await client.sendIncognito(OutgoingMessage(id: "m", text: "SAY vu"), with: [photo], to: conversation)
        try await until("the agent has it") { client.live.rooms[conversation]?.messages.last?.role == .agent }
        try await until("it is put away") { client.incognitoFiles(conversation).transfer(photo.id).state == .idle }
        let received = try #require(client.live.rooms[conversation]?.messages.first?.files.first)
        let url = try #require(await client.incognitoFiles(conversation).local(received))
        #expect(try digest(url) == digest(photo.url) && url.path().contains("/Incognito/"))
        #expect(try client.store.uploads().isEmpty && !isLeaving(photo) && !folder.appending(path: "app/Files").exists)
        await client.forgetIncognitoFiles(conversation)
        #expect(!url.exists)

        // The app is killed before the end of another one.
        try await client.openIncognito("other", .init(agent: "assistant"))
        try await client.sendIncognito(OutgoingMessage(id: "n", text: "SAY vu"), with: [photo], to: "other")
        #expect(Hideout.all.exists)
        _ = try Client(trial: Store())
        #expect(!Hideout.all.exists)
        await client.close()
    }

    /// All that is written of one is its id, for an app that is killed in the middle: the next one closes it.
    @Test func anIncognitoOneIsClosedLater() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, credentials = try await pair(server), id = newID()
        var client = try self.client(credentials)
        client.resume()
        try await until("the first connection") { client.isConnected }
        try await client.openIncognito(id, .init(agent: "assistant"))
        try await client.sendIncognito(OutgoingMessage(id: "m", text: "SAY vu"), to: id)
        try await until("the answer") { client.live.rooms[id]?.messages.last?.text == "vu" }
        await client.close()

        client = try self.client(credentials)
        let other = client.api
        #expect(await !isGone(id, other), "it is still on the server")
        client.resume()
        try await until("it is closed") { await isGone(id, other) }
        #expect(!folder.appending(path: "app/incognito.json").exists)
        // Nothing leaves for one that is over: the server would make a conversation of it.
        await #expect(throws: CancellationError.self) { try await client.sendIncognito(OutgoingMessage(text: "SAY perdu"), to: id) }
        #expect(await isGone(id, other))
        await client.close()
    }

    @Test func anIncognitoOneEndsAfterFifteenMinutes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, client = try client(await pair(server)), id = newID()
        client.resume()
        try await until("the first connection") { client.isConnected }
        try await client.openIncognito(id, .init(agent: "assistant"))
        try await until("it is open") { client.live.rooms[id] != nil }
        client.closeOldIncognito(since: .now - .seconds(14 * 60))
        #expect(client.isShown(incognito: id))
        client.closeOldIncognito(since: .now - .seconds(16 * 60))
        try await until("it is closed") { await isGone(id, client.api) }
        #expect(client.live.rooms[id] == nil)

        // Opened without a network, it has no room, and it ends too.
        await client.pause()
        let unknown = newID()
        client.shownIncognito[unknown] = .init(agent: "assistant")
        client.closeOldIncognito(since: .now - .seconds(16 * 60))
        try await until("it is over") { !client.isShown(incognito: unknown) }
        await client.close()
    }

    /// It was chosen before the conversation became private.
    @Test func anIncognitoOneBeginsWithItsEffort() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), client = try client(await pair(launched.server)), id = newID(), old = newID()
        client.resume()
        try await until("the first connection") { client.isConnected }
        try client.attachmentDrafts(old).keep(.ready(try await Preparation.prepare(
            try file("a.txt", size: 10).url, in: client.attachmentDrafts(old).folder)))
        try client.attachmentDrafts(old).move(to: client.incognitoDrafts(id))
        #expect(!client.attachmentDrafts(old).folder.exists && client.incognitoDrafts(id).waiting().count == 1)
        try await client.openIncognito(id, .init(agent: "assistant", effort: "high"))
        try await until("its effort") { client.live.rooms[id]?.conversation.effort == "high" }
        await client.closeIncognito(id)
        await client.close()
    }

    @Test func anIncognitoOneIsKept() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, client = try client(await pair(server)), id = newID()
        client.resume()
        try await until("the first connection") { client.isConnected }
        try await client.openIncognito(id, .init(agent: "assistant"))
        try await client.sendIncognito(OutgoingMessage(id: "m", text: "SAY vu"), to: id)
        try await until("the answer") { client.live.rooms[id]?.messages.last?.text == "vu" }
        #expect(try client.store.conversation(id) == nil)
        let drafts = client.incognitoDrafts(id)
        try drafts.keep(.ready(try await Preparation.prepare(try file("a.txt", size: 10).url, in: drafts.folder)))
        try await client.keepIncognito(id, draft: "la suite")
        #expect(try client.store.conversation(id) != nil && client.store.draft(id) == "la suite")
        #expect(client.attachmentDrafts(id).waiting().count == 1)
        #expect(try client.store.conversation(id)?.title == "SAY vu")
        try await until("its messages are here") { try client.store.thread(id).messages.count == 2 }
        await client.close()
        #expect(!folder.appending(path: "app/incognito.json").exists)
    }

    private func isGone(_ conversation: String, _ api: API) async -> Bool {
        do {
            _ = try await api.messages(conversation)
            return false
        } catch let error as APIError {
            return error.code == .notFound
        } catch {
            return false
        }
    }

    // MARK: Shared from another app

    /// The share extension, for as long as this lives. The app is closed.
    private func share(_ message: OutgoingMessage, _ files: [Attachment], _ api: API, _ shared: SharedFolder) async throws -> ShareSender.Outcome {
        let sender = ShareSender(api: api, shared: shared) { _ in .default }
        let ready = try files.map { file in
            let place = FilePlace(file.id, in: sender.folder(of: message.id))
            try file.copy(to: place)
            return Attachment(file: file.file, url: place.content!)
        }
        return try await sender.send(message, with: ready, to: "shared")
    }

    private func messages(_ api: API) async throws -> [Message] {
        try await api.messages("shared", around: 1).filter { $0.role == .user }
    }

    @Test func aShareComesOnce() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let credentials = try await pair(server, port: proxy.port), api = API(credentials, shelf: .none)
        let shared = SharedFolder(folder.appending(path: "group")), inbox = folder.appending(path: "group/inbox")
        let link = OutgoingMessage(id: "link", text: "Résume", shared: "Un article\nhttps://example.com/article")
        #expect(try await share(link, [], api, shared) == .sent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path()).filter { $0.hasSuffix(".json") }.isEmpty)

        // The app opens: it has nothing to say about it. Then a file, all of whose parts leave from the extension.
        let photo = try file("photo.jpg", size: 20 << 20)
        #expect(try await share(OutgoingMessage(id: "photo", text: ""), [photo], api, shared) == .sent)
        try await until("the file is there") { received(server, photo).exists }
        let client = try client(credentials, shared: shared)
        client.resume()
        try await until("the app has them") { try client.store.thread("shared").messages.count >= 3 && client.store.waitingConversations().isEmpty }
        try await until("it is put away") { try client.store.uploads().isEmpty && !shared.files(of: "photo").exists }
        #expect(try await messages(api).map(\.id) == ["link", "photo"])
        let kept = try #require(try client.store.messages(["photo"]).first?.files.first)
        #expect(try digest(#require(await client.files.local(kept))) == digest(photo.url))
        await client.pause()

        // Without a network, the item waits. The app sends it, with its file, once the network is back.
        proxy.close()
        let video = try file("vidéo.mov", size: 40 << 20)
        #expect(try await share(OutgoingMessage(id: "video", text: "Regarde"), [video], api, shared) == .waiting)
        #expect(shared.files(of: "video").exists)
        client.resume()
        #expect(try client.store.thread("shared").pending.map(\.message.id) == ["video"])
        try await proxy.open()
        try await until("the video is there", seconds: 60) { received(server, video).exists }
        #expect(try digest(received(server, video)) == digest(video.url))
        #expect(try await messages(api).map(\.id) == ["link", "photo", "video"])
        #expect(try await messages(api)[0].shared == link.shared)
        await client.close()
    }

    /// The extension was closed while it was preparing a file: nothing but its files says so.
    @Test func aShareThatWasGivenUp() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = SharedFolder(folder.appending(path: "group")), waiting = try file("photo.jpg", size: 100)
        for message in ["given up", "waiting"] { try waiting.copy(to: FilePlace(waiting.id, in: shared.files(of: message))) }
        try shared.add(.init(conversation: "c", message: OutgoingMessage(id: "waiting", text: "", files: [waiting.file])))
        shared.sweep()
        #expect(shared.files(of: "given up").exists)  // it may be open
        shared.sweep(before: .now + 1)
        #expect(!shared.files(of: "given up").exists && shared.files(of: "waiting").exists)
    }

    /// The server says no: the user is told at once, and nothing comes back later.
    @Test func aShareThatIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), api = API(try await pair(launched.server), shelf: .none)
        let shared = SharedFolder(folder.appending(path: "group")), photo = try file("photo.jpg", size: 100)
        var message = OutgoingMessage(id: "m", text: "")
        message.agent = "nobody"
        await #expect(throws: APIError.self) { try await share(message, [photo], api, shared) }
        var left = 0
        shared.empty { _ in left += 1 }
        #expect(left == 0 && !shared.files(of: "m").exists)
    }

    /// How many parts the server still misses. Null: it does not know this file.
    private func missing(_ server: TrialServer, _ attachment: Attachment) async throws -> Int? {
        let database = try DatabaseQueue(path: server.database.path(percentEncoded: false))
        let numbers = try await database.read {
            try String.fetchOne($0, sql: "SELECT coalesce(missing, '[]') FROM files WHERE id = ?", arguments: [attachment.id])
        }
        return try numbers.map { try JSONDecoder().decode([Int].self, from: Data($0.utf8)).count }
    }
}
