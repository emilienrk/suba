import Foundation

/// Keeps the database like the server's: it holds the stream open, and asks for the messages that are missing.
public actor Sync {
    enum Status: Equatable, Sendable {
        case connecting, open
        /// The server does not know this device any more.
        case removed
    }

    /// Two missed pings, and the connection is dead.
    static let silence: TimeInterval = 45
    private static let recent = 30, pagesAtOnce = 5

    private let api: API
    private let store: Store
    private let live: Live
    private let silence: TimeInterval
    private let onStatus: @Sendable (Status) async -> Void
    private let onErase: @Sendable (_ files: [String]) async -> Void
    private let patience = Patience()
    private var work: Task<Void, Never>?
    private var connection: Task<Void, any Error>?
    private var fillings: [String: Task<Void, any Error>] = [:]

    init(api: API, store: Store, live: Live, silence: TimeInterval = Sync.silence,
         onErase: @escaping @Sendable (_ files: [String]) async -> Void = { _ in }, onStatus: @escaping @Sendable (Status) async -> Void) {
        self.api = api
        self.store = store
        self.live = live
        self.silence = silence
        self.onStatus = onStatus
        self.onErase = onErase
    }

    // MARK: The connection

    func start() {
        guard work == nil else { return }
        work = Task {
            await patience.reset()  // the app is back: what failed before does not count
            await run()
        }
    }

    func stop() async {
        work?.cancel()
        await work?.value
        work = nil
        for filling in fillings.values { filling.cancel() }
    }

    /// The network changed: the connection may be dead without a word.
    func reconnect() async {
        await patience.wake()
        connection?.cancel()
    }

    private func run() async {
        while !Task.isCancelled {
            await patience.wait()
            if Task.isCancelled { break }
            let connection = Task { try await follow() }
            self.connection = connection
            do {
                try await withTaskCancellationHandler { try await connection.value } onCancel: { connection.cancel() }
            } catch let error as APIError where error.code == .unknownDevice {
                return await onStatus(.removed)
            } catch {}  // the next attempt says whether it lasts
            await onStatus(.connecting)
        }
    }

    /// One connection, until it ends.
    private func follow() async throws {
        let place: Store.Place
        if let known = try store.place() {
            place = known
        } else {
            try await store.restart(from: await api.bootstrap())
            guard let known = try store.place() else { return }
            place = known
        }
        let bytes = try await api.stream(epoch: place.epoch, after: place.revision, silence: silence)
        let opened = ContinuousClock.now
        var parser = EventParser(), isOpen = false
        defer {
            // A server that hangs up at once must not be asked again and again without a pause.
            if isOpen, ContinuousClock.now - opened > .seconds(5) { Task { await patience.reset() } }
        }
        for try await byte in bytes {
            if !isOpen {
                isOpen = true
                await onStatus(.open)
                Task { await self.fillRecent() }
                Task { await self.checkRooms() }
            }
            guard let event = parser.add(byte) else { continue }
            guard try await receive(event) else { return }
        }
    }

    /// False when the stream is over.
    private func receive(_ event: StreamEvent) async throws -> Bool {
        switch event.name {
        case "change":
            guard let revision = event.id else { break }
            let applied = try await store.apply(change: event.data, revision: revision)
            if !applied.settled.isEmpty { await live.settle(applied.settled) }
            for conversation in applied.unfilled { Task { try? await self.fill(conversation) } }
            if applied.hasDeleted { try? store.emptyJournal() }
            if !applied.files.isEmpty { await onErase(applied.files) }
        case "live":
            if let event = try? Wire.decode(Live.Event.self, from: event.data) { await live.apply(event) }
        case "incognito":
            if let change = try? Wire.decode(Live.IncognitoChange.self, from: event.data) { await live.apply(change) }
        case "reset":
            try await store.restart(from: await api.bootstrap())
            await patience.wake()
            return false
        default: break
        }
        return true
    }

    /// An incognito conversation may have ended while nobody listened.
    private func checkRooms() async {
        for room in await live.rooms.keys {
            do {
                _ = try await api.messages(room)
            } catch let error as APIError where error.code == .notFound {
                await live.forget(room: room)
            } catch {}
        }
    }

    // MARK: Messages

    /// So that there is something to read without a network from the first day.
    private func fillRecent() async {
        guard let missing = try? store.unfilled(among: Self.recent) else { return }
        await withTaskGroup(of: Void.self) { group in
            for (index, conversation) in missing.enumerated() {
                if index >= Self.pagesAtOnce { await group.next() }
                group.addTask { try? await self.fill(conversation) }
            }
        }
    }

    /// Brings the last messages of a conversation, unless they are already here.
    public func fill(_ conversation: String) async throws {
        if let filling = fillings[conversation] { return try await filling.value }
        let filling = Task { _ = try await page(of: conversation, older: false) }
        fillings[conversation] = filling
        defer { fillings[conversation] = nil }
        try await filling.value
    }

    /// Brings the messages before those that are here. False when there is nothing before them.
    public func loadOlder(_ conversation: String) async throws -> Bool {
        try await fill(conversation)
        return try await page(of: conversation, older: true)
    }

    private func page(of conversation: String, older: Bool) async throws -> Bool {
        while true {
            try Task.checkCancellation()
            guard let mark = try store.mark(conversation), older || !mark.isFilled else { return false }
            if older, mark.first == nil { return false }
            let page: Data
            do {
                page = try await api.messages(conversation, before: older ? mark.first : nil)
            } catch let error as APIError where error.code == .notFound {
                return false  // not there yet, or not any more: the stream says which
            }
            if let count = try await store.add(page: page, to: conversation, since: mark) { return count > 0 }
        }
    }
}
