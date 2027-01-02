import Foundation

/// What the widgets « Quotas » know: they read it without the app, and keep it for when the server does not answer.
public enum QuotaGlance: Equatable, Sendable {
    /// What iOS calls these widgets.
    public static let kind = "quotas"

    case unpaired
    /// The server has never answered.
    case unknown
    case known(SharedFolder.Quotas)

    // MARK: Reading

    /// Long enough for the CLIs to answer, and short enough for an extension.
    private static let patience: Duration = .seconds(12)

    /// Without the network.
    public static func kept() -> Self { kept(.group, Credentials.load()) }

    private static func kept(_ shared: SharedFolder?, _ credentials: Credentials?) -> Self {
        guard let credentials else { return .unpaired }
        return shared?.quotas(of: credentials.pairing.device).map(Self.known) ?? .unknown
    }

    /// `credentials` is asked again at the end: the iPhone may have been unpaired meanwhile, or paired with another server.
    static func read(_ shared: SharedFolder?, shelf: Access.Shelf? = nil, credentials: @Sendable () -> Credentials?) async -> Self {
        let paired = credentials()
        var glance = kept(shared, paired)
        guard let paired, !glance.isRecent(at: .now) else { return glance }
        let device = paired.pairing.device, api = API(paired, shelf: shelf ?? .keychain(of: device)), end = ContinuousClock.now + patience
        do {
            var usage: Usage
            repeat {
                usage = try await api.usage(timeout: 10)
                let quotas = SharedFolder.Quotas(device: device, usage)
                try? shared?.write(quotas)
                glance = .known(quotas)
                if usage.refreshing { try await Task.sleep(for: .seconds(2)) }
            } while usage.refreshing && ContinuousClock.now < end
        } catch let error as APIError where error.code == .unknownDevice {
            // It was removed from another device. The app erases the rest when it opens.
            shared?.forgetQuotas()
            return .unpaired
        } catch {}
        guard credentials()?.pairing.device == device else {
            shared?.forgetQuotas()
            return await read(shared, shelf: shelf, credentials: credentials)
        }
        return glance
    }

    /// Less than a minute ago, the server had nothing newer to say. When this is false after a reading, it did not answer.
    func isRecent(at now: Date) -> Bool {
        if case .known(let quotas) = self, let readAt = quotas.readAt { abs(now.timeIntervalSince(readAt)) < 60 } else { false }
    }

    /// iOS allows a widget some forty readings a day. It tries again sooner when the server did not answer.
    public func nextReading(after now: Date = .now) -> Date { now + (isRecent(at: now) ? 3_600 : 1_800) }

    /// For the gallery of iOS, before this iPhone knows anything.
    public static var example: Self {
        func window(_ label: String, _ used: Double, _ hours: Double) -> Usage.Window { .init(label: label, used: used, resetsAt: .now + hours * 3_600) }
        return .known(.init(device: "", readAt: .now, subscriptions: [
            .init(name: "claude", label: "Claude", at: .now, windows: [window("5 h", 42, 2), window("week", 31, 96)]),
            .init(name: "codex", label: "Codex", at: .now, windows: [window("5 h", 12, 4), window("week", 55, 48)]),
        ]))
    }

    // MARK: Showing

    /// What a widget shows from a date on.
    public struct Moment: Equatable, Sendable {
        public enum Problem: Equatable, Sendable { case unpaired, silent, noEngine }

        /// They read the quotas every hour: a statement that is older than this says that a CLI is silent, or the server.
        static let oldAfter: TimeInterval = 3 * 3_600

        public var date: Date
        /// Why there is nothing to show.
        public var problem: Problem?
        public var subscriptions: [Usage.Subscription] = []
        var isOffline = false

        /// When its CLI said it, if the user has to know.
        public func statement(of subscription: Usage.Subscription) -> Date? {
            subscription.at.flatMap { isOffline || date.timeIntervalSince($0) >= Self.oldAfter ? $0 : nil }
        }
    }

    /// Now, and each time that something changes without the network: a limit starts again, a statement gets old, and at midnight
    /// « demain » is over.
    ///
    /// There is a subscription for each wish, which is its name, or null for the widget to choose: see `Quotas.shown`.
    public func moments(_ wishes: [String?], preferred: String?, from now: Date = .now, calendar: Calendar = .current) -> [Moment] {
        switch self {
        case .unpaired: return [Moment(date: now, problem: .unpaired)]
        case .unknown: return [Moment(date: now, problem: .silent)]
        case .known(let quotas):
            let shown = quotas.shown(wishes, preferred: preferred)
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
            let changes = shown.flatMap { $0.windows.map(\.resetsAt) + [$0.at?.addingTimeInterval(Moment.oldAfter)] } + [midnight]
            return ([now] + Set(changes.compactMap(\.self).filter { $0 > now }).sorted()).map {
                Moment(date: $0, problem: shown.isEmpty ? .noEngine : nil, subscriptions: shown, isOffline: !isRecent(at: now))
            }
        }
    }
}

/// iOS draws all the widgets at the same time: one request is enough for them.
public actor QuotaReader {
    public static let shared = QuotaReader()

    private var reading: Task<QuotaGlance, Never>?

    public func read() async -> QuotaGlance {
        if let reading { return await reading.value }
        let reading = Task { await QuotaGlance.read(.group, credentials: Credentials.load) }
        self.reading = reading
        defer { self.reading = nil }
        return await reading.value
    }
}

extension Client {
    /// The widgets learn it too, once the CLIs have answered.
    public func usage() async throws -> Usage {
        let usage = try await api.usage()
        if let shared, !isClosed, !usage.refreshing {
            let device = api.pairing.device, isNew = shared.quotas(of: device)?.subscriptions != usage.backends
            try? shared.write(.init(device: device, usage))
            if isNew { onQuotas?() }
        }
        return usage
    }
}

extension SharedFolder {
    /// The last answer of the server about the quotas, whoever asked for it.
    public struct Quotas: Codable, Equatable, Sendable {
        /// That of the pairing: another one must not show them.
        var device: String
        /// Null while the server was still asking the CLIs.
        var readAt: Date?
        public var subscriptions: [Usage.Subscription]

        init(device: String, readAt: Date?, subscriptions: [Usage.Subscription]) {
            (self.device, self.readAt, self.subscriptions) = (device, readAt, subscriptions)
        }

        init(device: String, _ usage: Usage) {
            self.init(device: device, readAt: usage.refreshing ? nil : .now, subscriptions: usage.backends)
        }

        /// What a widget chooses is the CLI of the default agent, `preferred`: the next job goes there unless the user says otherwise.
        /// Then come the others, in the order of the server, and last those without a limit.
        func shown(_ wishes: [String?], preferred: String?) -> [Usage.Subscription] {
            func rank(_ one: Usage.Subscription) -> Int { (one.windows.isEmpty ? 2 : 0) + (one.name == preferred ? 0 : 1) }
            var others = subscriptions.sorted { rank($0) < rank($1) }
            return wishes.compactMap { wish in
                (others.firstIndex { $0.name == wish } ?? others.firstIndex { !wishes.contains($0.name) }).map { others.remove(at: $0) }
            }
        }
    }
}

extension Usage.Subscription {
    /// The limit with the least left is the one that stops the work first.
    public func byUrgency(at now: Date) -> [Usage.Window] { windows.sorted { $0.left(at: now) < $1.left(at: now) } }
}
