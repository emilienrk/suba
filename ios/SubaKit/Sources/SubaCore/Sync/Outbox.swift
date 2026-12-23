import Foundation

/// Sends what waits in the database, in order within a conversation. The conversations do not wait for each other.
///
/// What fails because of the network is tried again without end. What the server refuses stays there with its error.
public actor Outbox {
    private let api: API
    private let store: Store
    private let courier: Courier
    /// The server has a message: its files can follow.
    private let onAccept: @Sendable () async -> Void
    private var lines: [String: Line] = [:]
    private var isOpen = false
    private var isClosed = false

    /// A conversation being sent.
    private struct Line {
        let task: Task<Void, Never>
        let patience: Patience
    }

    init(api: API, store: Store, courier: Courier, onAccept: @escaping @Sendable () async -> Void = {}) {
        self.api = api
        self.store = store
        self.courier = courier
        self.onAccept = onAccept
    }

    // MARK: On the screen

    /// Sends from now on. What the background session was busy with starts again from here: sent twice, it is received once.
    func open() async {
        guard !isClosed else { return }
        isOpen = true
        await courier.cancel()
        send()
    }

    /// Something was added, or the network is back.
    public func send() {
        guard isOpen, let waiting = try? store.waitingConversations() else { return }
        for conversation in waiting {
            if let line = lines[conversation] {
                Task { await line.patience.wake() }
            } else {
                let patience = Patience()
                lines[conversation] = Line(task: Task { await empty(conversation, patience) }, patience: patience)
            }
        }
    }

    private func empty(_ conversation: String, _ patience: Patience) async {
        while isOpen, !Task.isCancelled, let item = try? store.next(in: conversation) {
            await patience.wait()
            guard !Task.isCancelled else { break }
            let result: Result<Data, any Error>
            do {
                let (method, path) = item.route
                result = .success(try await api.call(method, path, content: item.content))
            } catch {
                result = .failure(error)
            }
            if await settle(item, result) { await patience.reset() }
        }
        guard lines[conversation]?.patience === patience else { return }  // handed over, or started again since
        lines[conversation] = nil
        // Something may have been added between the last look and this.
        if (try? store.next(in: conversation)) != nil { send() }
    }

    /// True when this item does not have to be sent again.
    private func settle(_ item: OutboxItem, _ result: Result<Data, any Error>) async -> Bool {
        do {
            switch result {
            case .success(let answer):
                try await store.acknowledge(item, answer)
                guard item.kind == .message else { break }
                // In the background, iOS stops the app as soon as this is over. On the screen, the next message does not wait.
                if isOpen { Task { await onAccept() } } else { await onAccept() }
            case .failure(let error as APIError) where !error.isPassing:
                // The server does not know this device any more: the stream finds out too, and everything is erased.
                guard error.code != .unknownDevice, error.code != .unauthorized else { return false }
                try await store.refuse(item, item.isForgotten(after: error.code) ? nil : error.code.rawValue)
            case .failure:
                return false
            }
            return true
        } catch {
            return false  // the disk is full: the item is still there
        }
    }

    /// Nothing leaves any more, and nothing is under way once this returns.
    func close() async {
        (isOpen, isClosed) = (false, true)
        let tasks = lines.values.map(\.task)
        lines.removeAll()
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    // MARK: In the background

    /// The app leaves the screen: the next item of each conversation goes to a session that outlives it.
    func handOver() async {
        guard !isClosed else { return }
        isOpen = false
        for line in lines.values { line.task.cancel() }
        lines.removeAll()
        for conversation in (try? store.waitingConversations()) ?? [] { await handOver(conversation) }
    }

    private func handOver(_ conversation: String) async {
        guard !isOpen, !isClosed, let item = try? store.next(in: conversation) else { return }
        let (method, path) = item.route
        guard let request = try? await api.backgroundRequest(method, path), !isOpen, !isClosed else { return }
        courier.carry(request, content: item.content, id: item.id)
    }

    /// What iOS wakes the app for: an item has left, or failed. The next one of the same conversation follows.
    func delivered(_ id: String, _ result: Result<Data, any Error>) async {
        // On the screen, everything is sent again from here. The item may even have changed since: this answer is not its own.
        guard !isOpen, !isClosed, let item = try? store.outboxItem(id) else { return }
        // Without a network, iOS waits by itself: a failure here is better tried again when the app opens.
        guard await settle(item, result), let conversation = item.conversation else { return }
        await handOver(conversation)
    }
}

extension OutboxItem {
    var route: (API.Method, String) {
        switch kind {
        case .message: (.post, "/conversations/\(conversation ?? "")/messages")
        case .read: (.post, "/conversations/\(conversation ?? "")/read")
        case .block: (.post, "/blocks/\(id.dropFirst("block-".count))")
        case .conversation: (.patch, "/conversations")
        }
    }

    var content: Data {
        guard kind == .conversation, let changes = try? Wire.decode([String: JSON].self, from: Data(body.utf8)),
              let content = try? Wire.encode(changes.merging(["ids": [.string(conversation ?? "")]]) { $1 }) else { return Data(body.utf8) }
        return content
    }

    /// Nothing is left to say to the user.
    func isForgotten(after code: APIError.Code) -> Bool {
        switch kind {
        case .message: false
        // Already answered: from another device, or by us, if the server's word was lost on the way.
        case .block: code == .conflict || code == .notFound
        case .conversation, .read: true
        }
    }
}
