import Observation
import OSLog
import SubaCore
import SubaUI
import SwiftUI

/// What a conversation shows: its messages in the database, what waits in the outbox, and what is being written.
@MainActor @Observable
final class ChatModel {
    enum Change {
        /// The user wrote: the list goes to the bottom, wherever it was.
        case sent
        /// These rows have another content. Others may have come, gone or moved.
        case rows(Set<RowID>)
        case older
        case text
        /// Shows this message, which is loaded by now.
        case reveal(String)
        /// What the agent had just said, in this message, is one of its steps from now on. The list calls `fold` when it can keep it
        /// in its place.
        case folding(String)
    }

    static let signposter = OSSignposter(subsystem: "suba", category: "chat")

    let id: String
    let isIncognito: Bool
    let client: Client
    /// Of its messages.
    let files: Files
    /// Null until something is written in it.
    private(set) var conversation: Conversation?
    /// Who will answer the first message, and with what.
    private var first: Conversation.Choice
    /// Newest first, as the table wants them.
    @ObservationIgnored private(set) var rows: [MessageRow] = []
    @ObservationIgnored var onChange: ((Change) -> Void)?
    /// The answer that works, or that waits for its turn, for the line above the field.
    private(set) var working: MessageRow?
    /// Those that work for it, over or not, in the order that they were made.
    private(set) var subAgents: [SubAgent] = []
    /// One of them, to open over this conversation.
    var opened: String?
    /// The only one that can be resumed.
    private(set) var lastAnswer: String?
    /// What a button asks of the server.
    let errand = Errand()
    /// A turn that failed because its CLI is signed out: the user signs it in again.
    var reconnecting: MessageRow? {
        didSet {
            // A keyboard that comes back as the sheet closes hides the field: `keyboardLayoutGuide` does not see it.
            if reconnecting != nil { closeKeyboard() }
        }
    }
    private(set) var isEmpty = true
    let draft: Draft
    let attachments: Attachments
    /// Shows the files of the messages.
    let opener = FileOpener()
    /// The message whose text is in a sheet, to choose a passage of.
    var selecting: MessageRow?
    var isSearching = false
    private var usualModels = (UserDefaults.standard.dictionary(forKey: Preferences.usualModels) as? [String: String] ?? [:]).filter { !isNoModel($0.value) }
    @ObservationIgnored private var unchosen: (answer: String, engine: String)?
    /// « Détails » is open.
    var isDetailed = false
    /// The keyboard is there.
    @ObservationIgnored var isWriting = false
    /// The keyboard is wanted, with the cursor after what is in the field.
    var isAsking = false
    /// Waits for a yes.
    var rewinding: Rewind?
    /// The conversation that goes on from this one, to open.
    var next: Router.Chat?
    /// It was incognito, and the server has forgotten it.
    private(set) var isOver = false
    /// A file of the user that cannot leave: once more, or never?
    var stuck: File?
    @ObservationIgnored private(set) lazy var voice = VoiceInput(conversation: id, isIncognito: isIncognito, first: { [weak self] in
        guard let self, conversation == nil else { return nil }
        return first
    }) { [weak self] note in
        guard let self else { throw CancellationError() }  // never: `close` waits for it
        justSent = note.file.id
        do {
            guard isIncognito else { return try client.send(note, first: first) }
            try await client.sendIncognito(OutgoingMessage(id: note.file.id, text: ""), with: [Attachment(file: note.file, url: note.url)], to: id)
        } catch {
            justSent = nil
            throw error
        }
    }

    /// First what can be on screen, and the rest right after: the conversation opens at once.
    private static let firstPage = 20, nextPages = 40

    @ObservationIgnored private var byID: [String: MessageRow] = [:]
    @ObservationIgnored private var contents: [String: MessageRow.Content] = [:]
    @ObservationIgnored private var headers: [MessageThread.Header] = []
    /// What waits in the outbox, by block.
    @ObservationIgnored private var answers: [String: MessageThread.Answer] = [:]
    /// The position of the first message that is loaded.
    @ObservationIgnored private var beginning = Int.max
    @ObservationIgnored private var isLoading = false
    /// What the list has not shown yet, by message: see `Change.folding`.
    @ObservationIgnored private var folding: [String: Live.Work] = [:]
    /// The steps that came while the list moved.
    @ObservationIgnored private var waiting: [String: [Step]] = [:]
    /// The user scrolls. Said by the list.
    @ObservationIgnored var isListMoving = false {
        didSet {
            guard !isListMoving, !waiting.isEmpty else { return }
            let come = waiting
            waiting = [:]
            for (id, steps) in come { if let row = byID[id] { take(steps, row) } }
        }
    }
    /// There is nothing before it, on the server either.
    @ObservationIgnored private var isWhole = false
    @ObservationIgnored private var justSent: String?
    /// Incognito: sent again, the same words keep their id, in case the server has them.
    @ObservationIgnored private var attempt: OutgoingMessage?
    @ObservationIgnored private var isKept = false
    @ObservationIgnored private var followers: [Task<Void, Never>] = []
    @ObservationIgnored private var entering: Task<Void, Never>?
    @ObservationIgnored private var isVisible = false
    /// From here to the first frame with messages, which the list ends.
    @ObservationIgnored var opening: OSSignpostIntervalState?

    init(id: String, first: Conversation.Choice, client: Client, attachments: Attachments, isIncognito: Bool = false) {
        opening = Self.signposter.beginInterval("Open")
        (self.id, self.client, self.isIncognito) = (id, client, isIncognito)
        files = isIncognito ? client.incognitoFiles(id) : client.files
        self.first = first
        draft = Draft(id, isIncognito ? nil : client.store)
        self.attachments = attachments
        guard !isIncognito else {
            (isWhole, beginning) = (true, .min)
            return
        }
        guard let thread = try? client.store.thread(id) else { return }
        let page = thread.messages.suffix(Self.firstPage)
        let found = Self.load(page.map(\.id), client.store)
        subAgents = (try? client.store.subAgents(of: id)) ?? []  // now: their line would push the others
        show(thread, found)
    }

    // MARK: Following

    /// From the moment it is on screen, until `close`.
    func open() {
        guard followers.isEmpty else { return }
        voice.open()
        followers = [
            isIncognito ? followRoom() : followStore(),
            Task { [weak self, live = client.live] in
                for await works in Observations({ live.works }) {
                    guard let self else { return }
                    self.show(works)
                }
            },
        ]
        if !isIncognito { followers += [Task { [client, id] in try? await client.sync.fill(id) }, followSubAgents()] }
    }

    private func followSubAgents() -> Task<Void, Never> {
        Task { [weak self, id, client] in
            var known: Set<String> = []
            do {
                for try await agents in client.store.followingSubAgents(of: id) {
                    guard let self else { return }
                    subAgents = agents
                    onChange?(.rows(Set(countSubAgents())))
                    // What they do is in their messages, which may not be here.
                    let new = agents.map(\.id).filter { known.insert($0).inserted }
                    if !new.isEmpty { Task { for agent in new { try? await client.sync.fill(agent) } } }
                }
            } catch {}
        }
    }

    private func countSubAgents() -> [RowID] {
        let counts = Dictionary(subAgents.compactMap { $0.conversation.launchedBy.map { ($0, 1) } }, uniquingKeysWith: +)
        return byID.values.filter { $0.show(agents: counts[$0.id] ?? 0) }.map { RowID(message: $0.id, part: .agents) }
    }

    /// Those that wait can join an answer, as long as there is one.
    private func letJoin() -> [RowID] {
        rows.filter { $0.show(canJoin: working != nil && $0.message.held == true && $0.message.isUntouched) }.map { RowID(message: $0.id, part: .join) }
    }

    /// This one works for another: it is in no list, and the user cannot give it away.
    var isSubAgent: Bool { conversation?.chief != nil }
    private var showsAsides: Bool { isSubAgent || Preferences.showsAsides }

    private func followStore() -> Task<Void, Never> {
        Task { [weak self, id, store = client.store] in
            do {
                for try await thread in store.following(id) {
                    guard let self else { return }
                    await self.follow(thread)
                }
            } catch {}
        }
    }

    private func followRoom() -> Task<Void, Never> {
        entering = Task { [client, id, first] in try? await client.openIncognito(id, first) }  // each message tries again
        return Task { [weak self, id, client] in
            // Without a network there is no room, and the conversation ends all the same when the app was away for too long.
            var wasShown = false, wasThere = false
            for await (isShown, room) in Observations({ (client.isShown(incognito: id), client.live.rooms[id]) }) {
                guard let self else { return }
                if wasShown, !isShown, !self.isKept { return self.isOver = true }
                wasShown = isShown
                if let room {
                    wasThere = true
                    self.show(room.thread, await Self.parseAside(room.messages.filter { self.contents[$0.id]?.message.rev != $0.rev }))
                } else if wasThere, !self.isKept {
                    return self.isOver = true
                }
            }
        }
    }

    func close() {
        for follower in followers { follower.cancel() }
        followers = []
        onChange = nil
        guard !isIncognito else { return leaveIncognito() }
        draft.save()
        Task {
            await voice.close()
            draft.save()  // the last words that were dictated
            await Voice.shared.lookForLost(in: id, client)
        }
    }

    private func leaveIncognito() {
        let shown = Set(rows.flatMap { [$0.id] + $0.message.files.map(\.id) })
        Task {
            Voice.shared.player.forget(shown)
            await voice.close()
            // After what is under way, which would open it again.
            await entering?.value
            for await isBusy in Observations({ [errand] in errand.isRunning }) where !isBusy { break }
            guard !isKept else { return }
            await client.closeIncognito(id)
            await attachments.abandon()
        }
    }

    private typealias Loaded = [(message: Message, blocks: [MarkdownBlock])]

    private nonisolated static func load(_ ids: [String], _ store: Store) -> Loaded {
        parse((try? store.messages(ids)) ?? [])
    }

    private nonisolated static func parse(_ messages: [Message]) -> Loaded {
        messages.map { message in
            (message, message.role == .agent && !message.isUnderWay ? MarkdownParser.blocks(message.text) : [])
        }
    }

    @concurrent private static func loadAside(_ ids: [String], _ store: Store) async -> Loaded { load(ids, store) }

    @concurrent private static func parseAside(_ messages: [Message]) async -> Loaded { parse(messages) }

    private func follow(_ thread: MessageThread) async {
        let known = Dictionary(uniqueKeysWithValues: headers.map { ($0.id, $0.rev) })
        if let last = thread.messages.last, last.position < beginning {  // the first ones, or another run
            beginning = thread.messages.suffix(Self.firstPage).first?.position ?? .max
        }
        let start = beginning
        let changed = thread.messages.filter { $0.position >= start && (known[$0.id] != $0.rev || byID[$0.id] == nil) }
        show(thread, await Self.loadAside(changed.map(\.id), client.store))
    }

    /// Puts the rows in line with the database. `loaded` are the messages that changed, or that are new.
    private func show(_ thread: MessageThread, _ loaded: Loaded) {
        conversation = thread.conversation
        (headers, answers) = (thread.messages, thread.answers)
        if beginning == .max, let first = loaded.first { beginning = first.message.position }
        let fresh = Dictionary(uniqueKeysWithValues: loaded.map { ($0.message.id, $0) })
        var changed: Set<RowID> = [], next: [MessageRow] = []

        func row(_ content: MessageRow.Content, _ blocks: @autoclosure () -> [MarkdownBlock]) -> MessageRow {
            let id = content.message.id
            guard let row = byID[id] else {
                contents[id] = content
                let work = client.live.works[id]
                let row = MessageRow(content, blocks: blocks(), written: work?.text ?? "", saysAll: isSubAgent)
                byID[id] = row
                if let work { follow(work, row) }
                return row
            }
            guard contents[id] != content else { return row }
            contents[id] = content
            let wasWriting = row.isWriting
            if folding[id] != nil { fold(row) }
            let wasUnderWay = row.message.isUnderWay
            row.update(content, blocks: blocks())
            if wasUnderWay, !row.message.isUnderWay {
                // What came by the stream may have missed some, or have taken for a step what is in the answer.
                row.needsSteps = true
                if showsAsides { Task { await loadSteps(row) } }
            }
            // The list follows the text of an answer being written by itself.
            changed.formUnion(wasWriting && row.isWriting ? row.ids.filter { !$0.isText } : row.ids)
            return row
        }

        for header in headers where header.position >= beginning {
            guard let message = fresh[header.id]?.message ?? contents[header.id]?.message else { continue }
            next.append(row(content(message), fresh[header.id]?.blocks ?? byID[header.id]?.answer?.blocks.map(\.content) ?? []))
        }
        for pending in thread.pending {
            next.append(row(.init(message: Message(pending), delivery: pending.error.map(MessageRow.Delivery.refused) ?? .leaving), []))
        }

        let ids = Set(next.map(\.id))
        for id in byID.keys where !ids.contains(id) { (byID[id], contents[id]) = (nil, nil) }
        rows = next.reversed()
        (isEmpty, working) = (rows.isEmpty, rows.first { $0.message.isUnderWay })
        changed.formUnion(groupPictures() + countSubAgents() + letJoin())
        learnUsualModel()
        // Nothing from above a wave can be resumed.
        let last = rows.first { $0.message.isAnswer || $0.message.fresh == true }
        lastAnswer = last?.message.isAnswer == true ? last?.id : nil
        if let justSent, byID[justSent] != nil {
            self.justSent = nil
            onChange?(.sent)
        }
        onChange?(.rows(changed))
        markRead()
    }

    private func content(_ message: Message) -> MessageRow.Content {
        .init(message: message, answers: answers.filter { answer in message.blocks.contains { $0.id == answer.key } })
    }

    /// Pictures sent one after the other show together, with the first of their messages. Gives the rows that changed.
    private func groupPictures() -> [RowID] {
        var changed: [RowID] = []
        func show(_ pictures: [File], in message: Message) {
            if byID[message.id]?.show(pictures) == true { changed.append(RowID(message: message.id, part: .album)) }
        }
        // A wave parts the pictures sent just before it from those sent just after.
        let groups = Album.groups(rows.reversed().map(\.message)).flatMap { group in
            group.reduce(into: [[Message]]()) { if $0.isEmpty || $1.fresh == true { $0.append([$1]) } else { $0[$0.count - 1].append($1) } }
        }
        for group in groups {
            show(group.flatMap(\.looseFiles).filter { $0.kind == .image && !$0.isDeleted }, in: group[0])
            for message in group.dropFirst() { show([], in: message) }
        }
        return changed
    }

    private func show(_ works: [String: Live.Work]) {
        for row in rows.prefix(40) where row.message.isUnderWay {
            guard let work = works[row.id] else { continue }
            if folding[row.id] != nil || movesText(work, row) {
                folding[row.id] = work
                onChange?(.folding(row.id))
                continue
            }
            let before = row.actionCount, past = row.past
            follow(work, row)
            if row.actionCount != before { onChange?(.rows([RowID(message: row.id, part: .work)])) }
            if row.past != past { onChange?(.rows(Set((row.past + [.text(0)]).map { RowID(message: row.id, part: $0) }))) }
            onChange?(.text)
        }
    }

    /// Its text goes from the answer to the steps, both of which show it.
    private func movesText(_ work: Live.Work, _ row: MessageRow) -> Bool {
        showsAsides && row.answer?.isEmpty == false && work.steps.count { $0.kind == .text } > row.steps?.count { $0.kind == .text } ?? 0
    }

    func fold(_ row: MessageRow) {
        guard let work = folding.removeValue(forKey: row.id) else { return }
        row.follow("")
        follow(work, row)
    }

    private func follow(_ work: Live.Work, _ row: MessageRow) {
        if row.steps != work.steps { row.steps = work.steps }
        // While the agent does something else, what it said stays, until it says more.
        if !work.text.isEmpty { row.follow(work.text) }
    }

    // MARK: Older messages

    /// Does nothing when the beginning of the conversation is already there.
    func loadOlder() {
        guard !isLoading, !isWhole else { return }
        isLoading = true  // now: the list asks once for each row that shows
        Task { _ = await loadPage() }
    }

    /// A result of a search: goes up to it, whatever it takes.
    func reveal(_ message: String) async {
        while byID[message] == nil {
            if isLoading {  // the list asked for a page too
                guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
            } else if !(await loadPage()) {
                return
            }
        }
        onChange?(.reveal(message))
    }

    /// False when nothing came: this is the beginning, or there is no network.
    private func loadPage() async -> Bool {
        isLoading = true
        defer { isLoading = false }
        var page = headers.filter { $0.position < beginning }.suffix(Self.nextPages)
        if page.isEmpty {
            guard let hasMore = try? await client.sync.loadOlder(id) else { return false }  // at the next scroll
            isWhole = !hasMore
            guard hasMore, let thread = try? client.store.thread(id) else { return false }
            page = thread.messages.filter { $0.position < beginning }.suffix(Self.nextPages)
        }
        guard let first = page.first else { return false }
        let loaded = await Self.loadAside(page.map(\.id), client.store)
        guard first.position < beginning else { return false }
        beginning = first.position
        for (message, blocks) in loaded.reversed() where byID[message.id] == nil {
            let content = content(message), row = MessageRow(content, blocks: blocks, saysAll: isSubAgent)
            (byID[message.id], contents[message.id]) = (row, content)
            rows.append(row)
        }
        let changed = groupPictures() + countSubAgents()
        onChange?(.older)
        if !changed.isEmpty { onChange?(.rows(Set(changed))) }
        return true
    }

    // MARK: What the user does

    /// With what waits above the field. False when it could not even be written on the iPhone.
    func send(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var message = OutgoingMessage(text: text)
        if conversation == nil {
            (message.agent, message.backend, message.model, message.effort) = (first.agent, first.backend, first.model, first.effort)
        }
        justSent = message.id
        do {
            try attachments.send(message)
            return true
        } catch {
            justSent = nil
            return false
        }
    }

    /// Nothing was said yet: it can still become private, or stop being.
    var isNew: Bool { isEmpty && (isIncognito || conversation == nil) }

    /// A neutral agent has no private conversation.
    var offersIncognito: Bool { isNew && agent?.isNeutral != true }

    var canTurn: Bool { offersIncognito && !errand.isRunning && !attachments.isPreparing && voice.isIdle }

    /// What takes its place, private or not any more, with what was being written. Under another id, so that nothing on this
    /// iPhone leads to a private one. Null when it did not work, and this one goes on.
    func turned() -> ChatModel? {
        guard canTurn else { return nil }
        // A voice note that did not leave: the user first sends it, or deletes it.
        if !isIncognito, Voice.shared.recorder.hasLeft(in: id) {
            voice.open()
            return nil
        }
        let words = draft.text, other = newID()
        draft.text = ""  // `close` would write it again
        do {
            if !isIncognito { try client.store.forget(draft: id) }
            let turned = ChatModel(
                id: other, first: choice, client: client, attachments: try attachments.moved(to: other, isIncognito: !isIncognito),
                isIncognito: !isIncognito)
            turned.draft.text = words
            turned.isAsking = isWriting
            return turned
        } catch {
            draft.text = words
            errand.problem = error.words()
            return nil
        }
    }

    /// It leaves the field once the server has it: nothing of it waits on the iPhone.
    func sendIncognito() {
        let written = draft.text, text = written.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = attempt.flatMap { $0.text == text ? $0 : nil } ?? OutgoingMessage(text: text)
        attempt = message
        errand.run { [self] in
            justSent = message.id
            do {
                try await attachments.sendIncognito(message)
            } catch {
                justSent = nil
                throw error
            }
            attempt = nil
            if draft.text == written { draft.text = "" }
        }
    }

    /// The server refuses while an agent works.
    var canKeep: Bool { !isEmpty && !errand.isRunning && working == nil && !attachments.isPreparing }

    func keep() {
        errand.run([.conflict: String(localized: "L’agent travaille encore. Garde la discussion quand il a fini.")]) { [self] in
            isKept = true  // before the answer: the stream may tell first that it is over
            do {
                try await client.keepIncognito(id, draft: draft.text)
            } catch {
                isKept = false
                throw error
            }
            next = Router.Chat(id: id)
        }
    }

    // MARK: Commands

    /// The server does not continue an incognito one elsewhere.
    var lastDone: MessageRow? {
        isIncognito ? nil : rows.first { $0.message.isAnswer && !$0.message.isUnderWay }
    }

    /// `/btw`: a question aside. It goes on from the last answer, in a conversation of its own.
    func askAside(_ question: String) {
        guard let last = lastDone else { return }
        errand.run { [self] in
            let aside = try await client.branch(from: last.message, in: id)
            try client.send(OutgoingMessage(text: question), to: aside)
            draft.text = ""
            draft.save()
            next = Router.Chat(id: aside, agent: choice.agent)
        }
    }

    /// `/new`: with the same agent, and as private as this one.
    func startAnother() {
        draft.text = ""
        let chat = Router.Chat(id: newID(), agent: choice.agent, isIncognito: isIncognito)
        if let agent, !isIncognito { client.begin(chat.id, with: agent) }
        next = chat
    }

    // MARK: Files

    func open(_ file: File) {
        if !file.complete, case .failed = files.transfer(file.id).state { return stuck = file }
        closeKeyboard()
        opener.open(file, in: files)
    }

    /// Its whole message comes back: the server does not give an agent a part of it.
    func takeBack(_ file: File) {
        guard let row = rows.first(where: { row in row.message.files.contains { $0.id == file.id } }) else { return }
        errand.run(Self.isTooLate) { [self] in try await takeBack(row.id) }
    }

    private static let isTooLate: [APIError.Code: String] = [.conflict: String(localized: "L’agent a déjà reçu ce message.")]

    private func takeBack(_ message: String) async throws {
        if isIncognito { try await client.api.deleteMessage(message) } else { try await client.takeBack(message) }
    }

    /// Words for the field, from a page. What the user was writing stays.
    func propose(_ words: String) {
        draft.text = Router.adding(words, to: draft.text)
    }

    // MARK: Voice

    /// What the player does with this answer, or with this voice note. Null when it has something else.
    func playback(of id: String) -> VoiceNoteView.Playback? {
        let player = Voice.shared.player
        guard player.item?.id == id else { return nil }
        let state: VoiceNoteView.Playback.State = switch player.state {
        case .loading: .loading
        case .playing: .playing
        case .paused: .paused
        }
        return .init(state, progress: player.progress, speed: player.speed)
    }

    func listen(to note: File) {
        play(note.id, speed: 1) { [files] player, item in
            try await player.toggle(item, .file { try await files.whole(note) })
        }
    }

    /// The server reads it, or the iPhone when the server cannot: without a network, above its limit, or if it has no voice.
    func listen(to row: MessageRow) {
        let text = row.message.text
        play(row.id, speed: Preferences.speed) { [client, isIncognito] player, item in
            // The server would send an incognito one to Microsoft.
            guard client.isConnected, !isIncognito, text.count <= 50_000 else { return try await player.toggle(item, .text(text)) }
            do {
                try await player.toggle(item, .download { try await client.api.speech(row.id) })
            } catch let error as APIError where error.code == .unavailable {
                try await player.play(item, .text(text))
            }
        }
    }

    /// `speed` is the first one: the user may change it on the way.
    private func play(_ id: String, speed: Double, _ work: @escaping (VoicePlayer, VoicePlayer.Item) async throws -> Void) {
        let player = Voice.shared.player, isLocked = isIncognito || conversation?.locked == true
        if player.item?.id != id { player.speed = speed }
        let title = isLocked ? nil : conversation?.name
        let item = VoicePlayer.Item(id: id, title: title ?? "Suba", subtitle: isLocked ? nil : agent?.name)
        Task {
            do {
                try await work(player, item)
            } catch is CancellationError {
            } catch {
                errand.problem = error is VoiceError ? String(localized: "Le son est déjà pris, par un appel ou par le micro.") : error.words()
            }
        }
    }

    func changeSpeed() {
        let player = Voice.shared.player, speeds = VoicePlayer.speeds
        player.speed = speeds[((speeds.firstIndex(of: player.speed) ?? -1) + 1) % speeds.count]
    }

    // MARK: The conversation

    /// From the next turn on.
    func change(_ changes: ConversationChanges) {
        if isIncognito {
            errand.run { [client, id] in try await client.api.changeConversations([id], changes) }
        } else if conversation == nil { first.apply(changes) } else { client.change([id], changes) }
    }

    /// Also gives up on what was to run again by itself.
    func stop() {
        errand.run { [client, id] in try await client.api.stop(id) }
    }

    func resume(_ row: MessageRow) {
        errand.run { [client, id, isIncognito] in
            try await client.api.resume(row.id)
            if !isIncognito { client.onSend?(id) }
        }
    }

    /// Another `backend` becomes the conversation's.
    func retry(_ row: MessageRow, with backend: String? = nil) {
        errand.run { [client, id, isIncognito] in
            try await client.api.retry(row.id, backend: backend)
            if !isIncognito { client.onSend?(id) }
        }
    }

    /// Takes back a message that no agent has had.
    func delete(_ row: MessageRow) {
        errand.run(Self.isTooLate) { [client] in try await client.api.deleteMessage(row.id) }
    }

    /// A message that waits for the end of the answer: the agent gets it now.
    func join(_ row: MessageRow) {
        errand.run { [client] in try await client.api.join(row.id) }
    }

    /// The field takes no voice note, nor what came from another app.
    func canEdit(_ row: MessageRow) -> Bool {
        let message = row.message
        return row.delivery == .received && message.isUntouched && message.shared?.isEmpty != false && !message.files.contains { $0.kind == .voice }
    }

    /// Takes a message back to the field, with its files: what it said cannot leave while the user changes it. Like `goBack`, the
    /// field has it before the server lets go of it.
    func edit(_ row: MessageRow) {
        errand.run(Self.isTooLate) { [self] in
            guard client.isConnected else { throw URLError(.notConnectedToInternet) }
            let message = row.message, before = draft.text, copies = try await attachments.copies(of: message.files, in: files)
            attachments.add(copies)
            if !message.text.isEmpty { propose(message.text) }
            draft.save()
            let proposed = draft.text
            do {
                try await takeBack(message.id)
            } catch let error as APIError where error.code == .conflict {
                if draft.text == proposed { draft.text = before }
                attachments.remove(copies)
                throw error
            }
            isAsking = true
        }
    }

    // MARK: From an earlier message

    /// Null when there is nothing to erase.
    func rewind(to row: MessageRow) -> Rewind? {
        guard row.delivery == .received, !isIncognito else { return nil }
        return Rewind(to: row.message, in: rows.reversed().filter { $0.delivery == .received }.map(\.message))
    }

    /// The question goes to the field first: it must not be lost if the answer of the server is.
    func goBack(_ rewind: Rewind) {
        let conflict = String(localized: "D’autres messages sont arrivés entre-temps : rien n’a été supprimé. Lis-les, puis recommence.")
        errand.run([.conflict: conflict]) { [self] in
            guard client.isConnected else { throw URLError(.notConnectedToInternet) }  // the field does not move for nothing
            let before = draft.text
            if !rewind.text.isEmpty { propose(rewind.text) }
            draft.save()
            let proposed = draft.text
            do {
                try await client.goBack(rewind)
            } catch let error as APIError where error.code == .conflict {
                if draft.text == proposed { draft.text = before }
                throw error
            }
            Voice.shared.player.forget(rewind.gone)
        }
    }

    /// The server starts from an answer that is over.
    func canBranch(from row: MessageRow) -> Bool {
        guard row.delivery == .received, !isIncognito, row.message.sender == nil else { return false }
        if row.message.role == .agent { return !row.message.isUnderWay }
        return rows.first { $0.message.role == .agent && $0.message.position < row.message.position }?.message.isUnderWay != true
    }

    func branch(from row: MessageRow) {
        errand.run { [self] in
            next = Router.Chat(id: try await client.branch(from: row.message, in: id), agent: choice.agent)
        }
    }

    /// Asks for what the agent did, the first time.
    func toggleWork(_ row: MessageRow) {
        row.isTouched = true
        row.isExpanded.toggle()
        guard row.isExpanded, !row.message.isUnderWay else { return }
        Task {
            if let steps = try? await client.api.steps(row.id) { take(steps, row) }
        }
    }

    /// Before anyone asks, for what the agent said between them. Those of an answer at work come by themselves.
    func loadSteps(_ row: MessageRow) async {
        guard row.needsSteps, !row.message.isUnderWay else { return }
        if let steps = try? await client.api.steps(row.id), !row.message.isUnderWay { take(steps, row) }
    }

    /// Under a finger, a row that grows would run over the next one: they wait for the list to stop.
    private func take(_ steps: [Step], _ row: MessageRow) {
        guard !isListMoving || row.isTouched else { return waiting[row.id] = steps }
        row.needsSteps = false
        guard row.steps != steps else { return }
        row.steps = steps
        onChange?(.rows([RowID(message: row.id, part: .work)]))
    }

    /// The user has just changed `Preferences.asides`.
    func asidesChanged() {
        guard !isSubAgent else { return }
        if Preferences.showsAsides {
            for row in rows.prefix(40) where row.message.isUnderWay {
                // What the answer still shows may be a step already.
                guard let work = client.live.works[row.id], work.text.isEmpty, work.steps.contains(where: { $0.kind == .text }), row.answer?.isEmpty == false else { continue }
                folding[row.id] = work
                onChange?(.folding(row.id))
            }
        }
        onChange?(.rows(Set(rows.map { RowID(message: $0.id, part: .work) })))
    }

    /// Kept as long as the app: a half-filled form is still there after a look at another conversation.
    private static let drafts = BlockDrafts()
    private let ownDrafts = BlockDrafts()

    /// What the cards of a message do.
    func actions(of message: String) -> BlockActions {
        BlockActions(
            drafts: isIncognito ? ownDrafts : Self.drafts,
            answer: { [client, id, isIncognito] block, answer in
                switch answer {
                case _ where isIncognito, .secret, .approved, .refused: _ = try await client.api.answer(block.id, answer)
                default: try client.answer(block.id, in: id, answer)
                }
            },
            perform: { [id] block, _ in try await PhoneTool.perform(block, of: message, in: id) },
            picture: picture,
            retry: { [client] in client.retry(block: $0.id) },
            discard: { [client] in client.discard(block: $0.id) },
            onFold: { [weak self] in self?.row(message)?.isTouched = true })
    }

    var picture: BlockActions.Picture {
        { [files] in try await files.picture($0, isWhole: $1 == .whole) }
    }

    /// Everything that the agent wrote is on screen: what comes under it can show.
    func answerShown(_ row: MessageRow) {
        onChange?(.rows([]))
    }

    /// The conversation is on the screen, or not any more. Next to the app that the user works in, nothing rings about it, but it is
    /// not read. A private one, which never says that it was read, would not ring afterwards either: it has to be in front.
    func setVisible(_ isVisible: Bool, isInFront: Bool = true) {
        self.isVisible = isVisible && isInFront
        // The next conversation may show before this one goes.
        if isVisible, isInFront || !isIncognito { client.shown = id } else if client.shown == id { client.shown = nil }
        markRead()
    }

    /// Up to the answer being written: it is not read before it is over.
    private func markRead() {
        guard isVisible, !isIncognito else { return }
        let end = rows.last { $0.message.isUnderWay }?.message.position ?? .max
        guard let last = headers.last(where: { $0.position < end }), last.position > conversation?.readThrough ?? 0 else { return }
        client.markRead(id, through: last.position)
    }

    func row(_ id: String) -> MessageRow? { byID[id] }

    /// The last message on the screen: what a sub-agent did is not.
    var newest: String? { rows.first { !$0.message.isHidden }?.id }

    /// What the user wrote here, newest first.
    var sent: [String] { rows.map(\.message).filter { $0.role == .user && $0.sender == nil && [.chat, .copy].contains($0.kind) }.map(\.text) }

    /// Those of the list, newest first. No wave at the very top: what is above it is not there yet.
    var ids: [RowID] {
        var ids = rows.flatMap(\.ids)
        if ids.last?.part == .wave { ids.removeLast() }
        return ids
    }

    /// The message whose rows show this one: its pictures may be with those of a message before it.
    func holder(of message: String) -> String {
        guard let index = rows.firstIndex(where: { $0.id == message }) else { return message }
        return rows[index...].first { !$0.ids.isEmpty }?.id ?? message
    }

    /// The answer whose text is coming on screen.
    var writing: MessageRow? { rows.prefix(40).first(where: \.isWriting) }

    /// Who answers the next message, and with what. Null for the agent's.
    var choice: Conversation.Choice { conversation?.choice ?? first }

    var agent: Agent? { client.agent(choice.agent) }
    var backend: String { choice.backend ?? agent?.backend ?? "" }
    /// What the model goes back to when none is chosen.
    var agentModel: String? { agent?.models[backend] }

    private var chosenModel: String? {
        let model = choice.model ?? agentModel
        return model == "default" ? nil : model
    }

    /// The model that answers the next message. Null as long as no answer has said it.
    var answering: Backend.Model? { (chosenModel ?? usualModels[backend]).map { client.model($0, of: backend) } }
    /// Or that of its engine.
    var modelName: String { answering?.label ?? client.backends.first { $0.name == backend }?.label ?? Backend.name(backend) }

    /// Like the server's `usual_effort`. Null: the CLI decides.
    private var effort: String? {
        if let chosen = choice.effort ?? agent?.effort { return chosen }
        guard let engine else { return nil }
        if let model = chosenModel {
            if let usual = client.modelChoices.effort(model, of: engine) { return usual }
            // An id of Antigravity that is not in its list has an effort of its own.
            if backend == "agy", !engine.models.contains(where: { $0.id == model }) { return nil }
        }
        return client.modelChoices.effort(of: engine)
    }

    /// Under the title. Not the model, which is beside the field.
    var subtitle: String {
        if isIncognito { return String(localized: "Effacée quand tu quittes") }
        return [agent?.name, effort.map { $0 == "none" ? String(localized: "Aucun effort") : Backend.effortName($0) }].compactMap(\.self).joined(separator: " · ")
    }

    /// `<synthetic>`: Claude wrote the answer without any model, and an older server says so as it is.
    private static func isNoModel(_ name: String) -> Bool { name.hasPrefix("<") }

    /// From an answer that began while no model was chosen.
    private func learnUsualModel() {
        if let working {
            if working.id != unchosen?.answer { unchosen = chosenModel == nil ? (working.id, backend) : nil }
        } else if let (answer, engine) = unchosen {
            unchosen = nil
            guard let message = byID[answer]?.message, message.backend == engine, let model = message.model, !Self.isNoModel(model) else { return }
            usualModels[engine] = model
            UserDefaults.standard.set(usualModels, forKey: Preferences.usualModels)
        }
    }
}

extension Message {
    /// A message that waits in the outbox, as it will look once it is received.
    init(_ pending: MessageThread.Pending) {
        self.init(id: pending.message.id, position: .max, role: .user, status: .waiting, text: pending.message.text)
        createdAt = pending.createdAt
        shared = pending.message.shared
        opening = pending.message.opening
        files = (pending.message.files ?? []).map { File($0, at: pending.createdAt) }
    }
}

/// What is being written in the field. It survives the app.
@MainActor @Observable
final class Draft {
    var text: String { didSet { saveSoon() } }

    @ObservationIgnored private let conversation: String
    /// Null: it is only in memory.
    @ObservationIgnored private let store: Store?
    @ObservationIgnored private var saved: String
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(_ conversation: String, _ store: Store?) {
        self.conversation = conversation
        self.store = store
        saved = (try? store?.draft(conversation)) ?? ""
        text = saved
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task {
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            save()
        }
    }

    func save() {
        saving?.cancel()
        guard let store, text != saved, (try? store.keep(draft: text, of: conversation)) != nil else { return }
        saved = text
    }
}
