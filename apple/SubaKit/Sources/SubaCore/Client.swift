import Foundation
import Network
import Observation

/// Everything between the app and its server. The screens read `store`, `live` and the lists below; what the user does goes
/// through the functions of this class, or through `api` when it cannot wait for the network.
@MainActor @Observable
public final class Client {
    public let api: API
    public let store: Store
    public let live: Live
    public let sync: Sync
    /// Of the messages. Those of an incognito conversation are in `incognitoFiles`.
    public let files: Files

    /// The first one is the default agent.
    /// The default one first, and the neutral ones last.
    public private(set) var agents: [Agent] = []
    public private(set) var tasks: [ScheduledTask] = []
    public private(set) var devices: [Device] = []
    public private(set) var settings: ServerSettings?
    /// What was just chosen, until the server has it. See `modelChoices`.
    var wantedChoices: ModelChoices?
    /// Those of a server that is too old to keep them.
    var localChoices: ModelChoices
    @ObservationIgnored let defaults: UserDefaults
    /// The CLIs, as `loadBackends` last found them, maybe before this launch. Empty until the first time.
    public private(set) var backends: [Backend] = []

    /// The stream is open: what is on the screen is what the server has.
    public private(set) var isConnected = false
    /// Three seconds without a connection: long enough to say it.
    public private(set) var isOffline = false
    /// The server does not know this device any more: everything here has to be erased.
    public private(set) var isRemoved = false

    /// The conversation before the eyes of the user, here: no device rings about it.
    @ObservationIgnored public var shown: String? { didSet { if shown != oldValue { sayShown() } } }
    /// The conversations whose answer goes to a shortcut, by request. The server takes one for a conversation on the screen: nothing rings about
    /// it, unless it is still unread once nobody waits any more, or once the app is dead. It only knows of one at a time: another may ring.
    @ObservationIgnored var awaited: [String: String] = [:] { didSet { if awaited != oldValue { sayShown() } } }
    @ObservationIgnored private var saying: Task<Void, Never>?

    /// The user has just sent a message, in this conversation.
    @ObservationIgnored public var onSend: (@MainActor (String) -> Void)?
    /// The widgets « Quotas » show older ones, or not those of the default agent any more.
    @ObservationIgnored public var onQuotas: (@MainActor () -> Void)?

    @ObservationIgnored private let outbox: Outbox
    @ObservationIgnored private let courier: Courier
    @ObservationIgnored let uploads: Uploads
    @ObservationIgnored var hideouts: [String: Hideout] = [:]
    /// The agent of those that are open here, by id.
    var shownIncognito: [String: Conversation.Choice] = [:]
    @ObservationIgnored var leftAt: ContinuousClock.Instant?
    /// By engine and agent: see `loadCommands`.
    var commands: [[String]: [Command]] = [:]
    @ObservationIgnored let shared: SharedFolder?
    @ObservationIgnored let folder: URL?
    /// Until the abandoned drafts are erased.
    @ObservationIgnored var unsweptSince: Date? = .now
    @ObservationIgnored private let cache: URL
    @ObservationIgnored private var followers: [Task<Void, Never>] = []
    @ObservationIgnored private var offlineSoon: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private(set) var isClosed = false
    @ObservationIgnored private var lifecycle: Task<Void, Never>?

    @ObservationIgnored private var backendsAskedAt: ContinuousClock.Instant?

    static let offlineAfter: Duration = .seconds(3)
    /// The server takes seconds to ask each CLI.
    static let backendsLast: Duration = .seconds(300)

    /// `folder` is where the database is, and what waits to leave.
    public convenience init(_ credentials: Credentials, folder: URL, shared: SharedFolder?) throws {
        try self.init(api: API(credentials), store: Store(folder: folder), folder: folder, shared: shared,
                      background: Courier.configuration, parts: PartSender.background(PartSender.name),
                      cache: .cachesDirectory.appending(path: "Files", directoryHint: .isDirectory))
    }

    /// Without a server, for the trials: `resume` must not be called.
    package convenience init(trial store: Store) throws {
        let nowhere = Pairing(url: URL(string: "http://127.0.0.1:9")!, headers: [:], device: "")
        try self.init(api: API(Credentials(pairing: nowhere, key: DeviceKey()), shelf: .none), store: store, folder: nil, shared: nil,
                      background: .ephemeral)
    }

    init(api: API, store: Store, folder: URL?, shared: SharedFolder?, background: URLSessionConfiguration,
         parts: URLSessionConfiguration = .default, cache: URL? = nil, silence: TimeInterval = Sync.silence,
         defaults: UserDefaults = .standard) throws {
        self.api = api
        self.store = store
        self.folder = folder
        self.shared = shared
        self.defaults = defaults
        localChoices = Self.localChoices(defaults)
        backends = Self.keptBackends(folder)
        self.cache = cache ?? (folder ?? .temporaryDirectory).appending(path: "Files", directoryHint: .isDirectory)
        live = Live()
        let outgoing = (folder ?? .temporaryDirectory).appending(path: "Outgoing", directoryHint: .isDirectory)
        courier = Courier(configuration: background, folder: outgoing)
        let leaving = outgoing.appending(path: "Files", directoryHint: .isDirectory), transfers = Transfers()
        files = Files(api: api, folder: self.cache, outgoing: leaving, transfers: transfers)
        uploads = Uploads(api: api, store: store, library: files, transfers: transfers, folder: leaving, configuration: parts)
        outbox = Outbox(api: api, store: store, courier: courier) { [uploads] in await uploads.send() }
        Hideout.eraseAll()
        // The sync outlives nothing: `close` stops it.
        let (statuses, status) = AsyncStream.makeStream(of: Sync.Status.self)
        sync = Sync(api: api, store: store, live: live, silence: silence, onErase: { [files] in await files.forget($0) }) { status.yield($0) }
        courier.listen { [outbox] in await outbox.delivered($0, $1) }
        show(try store.catalog())
        followers = [
            Task { [weak self] in for await status in statuses { self?.show(status) } },
            Task { [weak self, store] in
                do { for try await catalog in store.catalogs() { self?.show(catalog) } } catch {}
            },
            Task { [weak self, store, shared] in await Self.keepSnapshot(store, shared) { self?.onQuotas?() } },
            Task { [weak self] in await self?.followNetwork() },
        ]
    }

    // MARK: The life of the app

    /// The app is on the screen.
    public func resume() {
        guard !isRunning, !isClosed else { return }
        isRunning = true
        if let leftAt { closeOldIncognito(since: leftAt) }
        adoptShares()
        show(Sync.Status.connecting)
        inOrder { [sync, outbox] in
            await sync.start()
            await outbox.open()
        }
        showWaiting((try? store.uploads()) ?? [])
        // On its own: it asks the server a question for each file.
        Task { [uploads] in await uploads.open() }
    }

    /// The app leaves the screen: the notifications take over from the stream, and iOS from the outbox.
    public func pause() async {
        guard isRunning else { return }
        (isRunning, isConnected, leftAt) = (false, false, .now)
        offlineSoon?.cancel()
        offlineSoon = nil
        await inOrder { [sync, outbox, uploads] in
            await uploads.pause()
            await outbox.handOver()
            await sync.stop()
        }.value
    }

    /// One after the other: an app that comes and goes quickly must not end with an open stream in the background.
    @discardableResult
    private func inOrder(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let next = Task { [lifecycle] in
            await lifecycle?.value
            await work()
        }
        lifecycle = next
        return next
    }

    /// iOS started the app because something was sent in the background, by this session.
    public func whenDelivered(_ session: String, _ action: @escaping @Sendable () -> Void) {
        if session == PartSender.name {
            uploads.whenDone(action)
        } else if session.hasPrefix(ShareSender.session) {
            Task {
                await endShare(session)
                action()
            }
        } else {
            courier.whenDone(action)
        }
    }

    /// Something was added while the app is not on the screen.
    func leaveFromBackground() async {
        guard !isRunning else { return sendWaiting() }
        await inOrder { [outbox] in await outbox.handOver() }.value
    }

    /// Forgets everything that came from the server, and everything that was meant for it.
    public func erase() async {
        await close()
        shared?.erase()
        for folder in [folder, cache].compactMap(\.self) { try? FileManager.default.removeItem(at: folder) }
    }

    func close() async {
        (isRunning, isClosed) = (false, true)
        offlineSoon?.cancel()
        for follower in followers { follower.cancel() }
        await api.close()  // first: what is under way ends now, and not when the network gives up
        await inOrder { [sync, outbox] in
            await outbox.close()
            await sync.stop()
        }.value
        await uploads.close()
        for hideout in hideouts.values { await hideout.close() }
        courier.close()
        store.close()
    }

    // MARK: What the user does

    /// It is on the screen at once, and leaves when it can. It throws when there is no room left on the iPhone.
    ///
    /// The files leave after it. The conversation keeps its own copies: `attachments` can be erased as soon as this returns.
    ///
    /// `isTyped`: these are the words of its field, which is then empty.
    public func send(
        _ message: OutgoingMessage, with attachments: [Attachment] = [], to conversation: String, at date: Date = .now, isTyped: Bool = true
    ) throws {
        var message = message
        if !attachments.isEmpty {
            message.files = attachments.map(\.file)
            try uploads.keep(attachments)
        }
        try store.send(message, to: conversation, at: date, isTyped: isTyped)
        showWaiting(attachments.map(\.id))
        sendWaiting()
        onSend?(conversation)
    }

    public func change(_ conversations: [String], _ changes: ConversationChanges) {
        try? store.change(conversations, changes)
        sendWaiting()
    }

    /// In order, or the server could keep the one before. An older server does not know of it, and it is only a comfort.
    private func sayShown() {
        guard isConnected else { return }
        saying = Task { [api, shown = shown ?? awaited.values.first, saying] in
            await saying?.value
            try? await api.show(shown)
        }
    }

    public func markRead(_ conversation: String, through position: Int) {
        try? store.markRead(conversation, through: position)
        sendWaiting()
    }

    /// Not for a secret, nor to refuse what the iPhone was asked: these go at once, by `api.answer`. It throws when the answer
    /// could not even be written on the iPhone.
    public func answer(_ block: String, in conversation: String, _ answer: BlockAnswer) throws {
        try store.answer(block, in: conversation, answer)
        sendWaiting()
    }

    /// Something that the server refused: once more, or never.
    public func retry(_ message: String) {
        try? store.retry(message)
        sendWaiting()
    }

    public func discard(_ message: String) {
        let files = (try? store.files(of: message)) ?? []
        try? store.discard(message)
        if !files.isEmpty { Task { await uploads.forget(files) } }
    }

    /// The same for an answer to a block.
    public func retry(block: String) {
        retry(OutboxItem.id(ofBlock: block))
    }

    public func discard(block: String) {
        discard(OutboxItem.id(ofBlock: block))
    }

    /// Needs a connection, unless the server knows none of them. Nothing brings them back.
    public func delete(_ conversations: [String]) async throws {
        let known = conversations.filter { (try? store.conversation($0))?.rev != 0 }
        if !known.isEmpty { try await api.deleteConversations(known) }
        try store.forget(conversations)
    }

    /// Without a network, nothing else says that a file has not left.
    private func showWaiting(_ files: [String]) {
        for file in files where self.files.transfer(file).state == .idle { self.files.transfer(file).state = .waiting }
    }

    private func sendWaiting() {
        Task { await outbox.send() }
    }

    public func agent(_ id: String) -> Agent? {
        agents.first { $0.id == id }
    }

    public var usualAgents: [Agent] { agents.filter { !$0.isNeutral } }
    public var neutralAgents: [Agent] { agents.filter(\.isNeutral) }

    public func changeSettings(archiveAfterDays days: Int?) async throws {
        try await keep(api.archive(afterDays: days))
    }

    func keep(_ settings: ServerSettings) async throws {
        try await store.keep(settings: settings)
        self.settings = settings  // the store says it a little later
    }

    /// Asks for the list again when it is old, or when something has just changed: a CLI that was signed in.
    public func loadBackends(again: Bool = false) async {
        let now = ContinuousClock.now
        if !again, let last = backendsAskedAt, now - last < Self.backendsLast { return }
        backendsAskedAt = now
        do {
            var found = try await api.backends()
            // A CLI that did not give its list this time still has its models.
            for index in found.indices where found[index].models.isEmpty {
                found[index].models = backends.first { $0.name == found[index].name }?.models ?? []
            }
            backends = found
            keepBackends(found)
        } catch {
            if backendsAskedAt == now { backendsAskedAt = nil }
        }
    }

    // MARK: What it follows

    private func show(_ catalog: Store.Catalog) {
        (agents, tasks, devices) = (catalog.agents, catalog.tasks, catalog.devices)
        settings = catalog.settings
    }

    private func show(_ status: Sync.Status) {
        isConnected = isRunning && status == .open
        switch status {
        case .open:
            offlineSoon?.cancel()
            (offlineSoon, isOffline) = (nil, false)
            sweepDrafts()
            sayShown()
            Task { await closeLeftIncognito() }
            Task { await shareModelChoices() }
        case .connecting:
            guard isRunning, offlineSoon == nil else { return }
            offlineSoon = Task { [weak self] in
                guard (try? await Task.sleep(for: Self.offlineAfter)) != nil else { return }
                self?.isOffline = true
            }
        case .removed:
            isRemoved = true
        }
    }

    /// Returns once the conversations and the tasks are here as the server had them when this was called. False without a connection: they are as
    /// this device last knew them. Throws when the server refuses, such as a device that was removed.
    @discardableResult
    public func catchUp() async throws -> Bool {
        let now: Store.Place
        do { now = try await api.lastChange() } catch where error.isPassing { return false }
        let isHere = await store.reaches(.seconds(10)) { store in
            (try? store.place()).flatMap(\.self).map { $0.epoch == now.epoch && $0.revision >= now.revision } ?? false
        }
        guard isHere else { throw URLError(.timedOut) }  // one may have been locked: what is here is known to be old
        return true
    }

    private func followNetwork() async {
        var before: NWPath?
        for await path in NWPathMonitor() {
            defer { before = path }
            // From the Wi-Fi to 5G, the old connection would look alive for a while.
            guard isRunning, let before, path.status == .satisfied,
                  before.status != .satisfied || before.availableInterfaces.first != path.availableInterfaces.first else { continue }
            await reconnect()
        }
    }

    /// The old connection may be dead without a word: the network is another one, or the Mac was asleep.
    public func reconnect() async {
        guard isRunning else { return }
        await sync.reconnect()
        await outbox.send()
        Task { [uploads] in await uploads.send() }
    }

    /// What the extensions know of the conversations. Not the locked ones: a share sheet asks for no Face ID.
    private static func keepSnapshot(_ store: Store, _ shared: SharedFolder?, onDefaultBackend: () -> Void) async {
        guard let shared else { return }
        var last = shared.snapshot()
        do {
            for try await snapshot in store.snapshots() where snapshot != last {
                try? shared.write(snapshot)
                if snapshot.agents.first?.backend != last?.agents.first?.backend { onDefaultBackend() }
                last = snapshot
            }
        } catch {}
    }
}
