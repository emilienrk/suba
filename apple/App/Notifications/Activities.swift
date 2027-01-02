import ActivityKit
import Observation
import OSLog
import SubaCore
import SwiftUI

/// The Live Activities: one for each conversation at work that the user wrote in, or looks at. The app only starts them from the
/// screen. Then the server keeps them up to date, and so does the app while it is awake.
@MainActor @Observable
final class Activities {
    /// One of ours, as iOS has it.
    private struct Shown: Sendable {
        var id: String
        var attributes: AnswerActivity
        var state: AnswerState
        /// Otherwise it is over, and only stays for a while on the lock screen.
        var isActive: Bool
    }

    /// What decides of the activity of a conversation.
    private struct Look: Equatable, Sendable {
        var turn: Turn
        var actions: Int?
        var said: String?
        /// It is locked, incognito, or the user wants nothing to be seen.
        var isHidden: Bool
        var token: String?
        var isConnected: Bool
        var isOnScreen: Bool
        var again: Int
    }

    /// How long an activity that was stopped offers to go on. The server says the same.
    private static let leftFor: TimeInterval = 15 * 60
    /// Without news for that long, the server may well not be able to send any.
    private static let freshFor: TimeInterval = 10 * 60

    @ObservationIgnored private let client: Client
    @ObservationIgnored private let logger = Logger(subsystem: "suba", category: "activities")
    /// By conversation.
    private var turns: [String: Turn] = [:]
    /// The activity of each conversation, until it is over.
    private var current: [String: String] = [:]
    /// Apple's, by activity.
    private var tokens: [String: String] = [:]
    /// The tokens that the server has for the present turn, by activity.
    private var registered: [String: String] = UserDefaults.standard.dictionary(forKey: "activities") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(registered, forKey: "activities") }
    }
    /// To look again at a conversation although nothing that it depends on has changed.
    private var again = 0
    @ObservationIgnored private var starting: Set<String> = []
    /// The conversations being stopped by a button: their activity is not over, it offers to go on.
    @ObservationIgnored private var stopping: Set<String> = []
    /// The user has just sent something there.
    @ObservationIgnored private var wanted: Set<String> = []
    @ObservationIgnored private var followers: [String: [Task<Void, Never>]] = [:]
    @ObservationIgnored private var watchers: [String: [Task<Void, Never>]] = [:]

    init(_ client: Client) {
        self.client = client
        let present = Self.all()
        registered = registered.filter { id, _ in present.contains { $0.id == id } }
        for one in present where one.isActive {
            watch(one.id, one.attributes.conversation)
            follow(one.attributes.conversation)
        }
    }

    func close() {
        for task in followers.values.joined() { task.cancel() }
        for task in watchers.values.joined() { task.cancel() }
        registered = [:]
        Task { await Self.endAll() }
    }

    private static var isAllowed: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled && UserDefaults.standard.object(forKey: Preferences.liveActivity) as? Bool ?? true
    }

    // MARK: Following a conversation

    /// Takes away the one that offered to go on: it is done, or the user is back in the conversation.
    func clear(_ conversation: String) async {
        for one in Self.all() where one.attributes.conversation == conversation && !one.isActive { await Self.end(one.id, nil, .immediate, at: .now) }
    }

    /// The user wrote there, or resumed the work. Returns once the server can keep the activity up to date without the app, or
    /// when it takes too long.
    func start(_ conversation: String) async {
        guard Self.isAllowed else { return }
        wanted.insert(conversation)
        follow(conversation)
        let settled = Task { for await isSettled in Observations({ self.isSettled(conversation) }) where isSettled { break } }
        let limit = Task {
            try? await Task.sleep(for: .seconds(20))
            settled.cancel()
        }
        await settled.value
        limit.cancel()
        // An answer that ended just before the server had the token: nobody else would say so.
        guard await client.store.reaches(.seconds(1), { (try? $0.turn(conversation))?.isAtWork == false }) else { return }
        if let turn = try? client.store.turn(conversation), turn.conversation != nil { turns[conversation] = turn }
        if let look = look(conversation) { await show(look, conversation) }
    }

    private func isSettled(_ conversation: String) -> Bool {
        guard let turn = look(conversation)?.turn else { return false }
        return !turn.isAtWork || current[conversation].map { registered[$0] != nil } == true
    }

    /// Until its work is over and it has left the screen.
    func follow(_ conversation: String) {
        guard followers[conversation] == nil else { return }
        followers[conversation] = [
            Task { [weak self, store = client.store] in
                do { for try await turn in store.turns(conversation) { self?.turns[conversation] = turn } } catch {}
            },
            Task { [weak self] in
                var last: Look?
                for await look in Observations({ [weak self] in self?.look(conversation) }) {
                    guard let look, look != last else { continue }
                    last = look
                    await self?.show(look, conversation)
                }
            },
        ]
    }

    private func unfollow(_ conversation: String) {
        for task in followers.removeValue(forKey: conversation) ?? [] { task.cancel() }
        turns[conversation] = nil
    }

    private func look(_ conversation: String) -> Look? {
        let room = client.live.rooms[conversation]
        guard let turn = room.map(Turn.init) ?? turns[conversation] else { return nil }
        let work = turn.answer.flatMap { client.live.works[$0.id] }
        return Look(turn: turn, actions: work?.actions, said: work?.said.map { String($0.plain.prefix(200)) },
                    isHidden: room != nil || turn.conversation?.locked != false || client.device?.notify.hide == true,
                    token: current[conversation].flatMap { tokens[$0] }, isConnected: client.isConnected,
                    isOnScreen: AppModel.shared.router.shown == conversation, again: again)
    }

    private func show(_ look: Look, _ conversation: String) async {
        guard !stopping.contains(conversation) else { return }
        if look.isOnScreen || look.turn.isAtWork { await clear(conversation) }
        let active = present(conversation)
        guard look.turn.isAtWork else {
            wanted.remove(conversation)
            if let active, isOver(active, look) {
                await Self.end(active.id, nil, .immediate, at: .now)
            } else if active == nil, !look.isOnScreen {
                unfollow(conversation)
            }
            return
        }
        guard let active else {
            if look.isOnScreen || wanted.contains(conversation) { await request(look, conversation) }
            return
        }
        let state = state(look, active.state)
        if state != active.state { await Self.update(active.id, content(state)) }
        await register(active, look)
    }

    /// The server may speak of an answer that is not here yet. A conversation that is not here was deleted, or is incognito: then it
    /// comes back with the connection.
    private func isOver(_ active: Shown, _ look: Look) -> Bool {
        guard look.turn.conversation != nil else { return look.isConnected }
        return look.turn.answer?.id == active.state.message || active.state.status == .queued
            || (try? client.store.position(of: active.state.message)) != nil
    }

    private func state(_ look: Look, _ before: AnswerState?) -> AnswerState {
        guard let answer = look.turn.answer, answer.isUnderWay else {
            let start = before?.status == .queued ? before?.start : nil
            return AnswerState(waiting: look.turn.waiting ?? "", since: start ?? .now, hidden: look.isHidden)
        }
        // Without the stream, the server knows better.
        let before = before?.message == answer.id ? before : nil
        return AnswerState(answer, actions: look.actions ?? before?.actions ?? 0, said: look.said ?? before?.said, hidden: look.isHidden)
    }

    private func content(_ state: AnswerState) -> ActivityContent<AnswerState> {
        ActivityContent(state: state, staleDate: .now + Self.freshFor, relevanceScore: state.question == nil ? 50 : 100)
    }

    // MARK: Starting one

    private func request(_ look: Look, _ conversation: String) async {
        guard Self.isAllowed, let found = look.turn.conversation, starting.insert(conversation).inserted else { return }
        defer { starting.remove(conversation) }
        let state = state(look, nil), agent = client.agent(found.agent)
        let attributes = AnswerActivity(
            conversation: conversation, title: state.hidden ? "" : found.name, agent: state.hidden ? "" : agent?.name ?? "",
            avatar: state.hidden ? nil : agent?.avatar)
        do {
            watch(try await Self.request(attributes, content(state), .token), conversation)
        } catch {  // the app is not on the screen, or there are too many
            logger.notice("no activity: \(error)")
        }
    }

    private func present(_ conversation: String) -> Shown? {
        current[conversation].flatMap { id in Self.all().first { $0.id == id && $0.isActive } }
    }

    private func watch(_ id: String, _ conversation: String) {
        current[conversation] = id
        watchers[id] = [
            Task { [weak self] in for await token in Self.tokens(of: id) { self?.tokens[id] = token } },
            Task { [weak self] in
                for await _ in Self.end(of: id) {}
                guard !Task.isCancelled else { return }
                self?.forget(id, conversation)
            },
        ]
    }

    private func forget(_ id: String, _ conversation: String) {
        (tokens[id], registered[id]) = (nil, nil)
        if current[conversation] == id { current[conversation] = nil }
        for task in watchers.removeValue(forKey: id) ?? [] { task.cancel() }
        again += 1
    }

    /// Gives its token to the server, for each turn: once an answer is over, the server forgets it.
    private func register(_ active: Shown, _ look: Look) async {
        if let answer = look.turn.answer, !answer.isUnderWay, active.state.message == answer.id { registered[active.id] = nil }
        guard let token = tokens[active.id], registered[active.id] != token, let message = look.turn.known else { return }
        if (try? await client.api.setActivity(message, token: token)) != nil { registered[active.id] = token }
    }

    // MARK: Stopping

    /// `stop` returns the answer as it was left. The activity stays on the lock screen, to go on from there.
    func stop(_ conversation: String, _ stop: () async throws -> Message?) async throws {
        guard stopping.insert(conversation).inserted else { return }
        defer {
            stopping.remove(conversation)
            again += 1
        }
        let active = present(conversation)
        if var state = active?.state, let active {
            state.isStopping = true
            await Self.update(active.id, content(state))
        }
        do {
            let answer = try await stop()
            guard let active else { return }
            var left = answer.map { AnswerState($0, actions: active.state.actions, said: active.state.said, hidden: active.state.hidden) } ?? active.state
            if answer == nil { (left.status, left.question) = (.stopped, nil) }
            await leave(active, left)
        } catch {
            if let active { await Self.update(active.id, content(active.state)) }
            throw error
        }
    }

    private func leave(_ active: Shown, _ state: AnswerState) async {
        guard state.status == .stopped else { return await Self.end(active.id, nil, .immediate, at: .now) }  // it was done before
        let policy = ActivityUIDismissalPolicy.after(.now + Self.leftFor), content = ActivityContent(state: state, staleDate: nil)
        // The server ends it too, perhaps later than us: iOS leaves aside what is older than what it has.
        await Self.end(active.id, content, policy, at: .now + 60)
        guard !Self.all().contains(where: { $0.id == active.id }) else { return }
        // Too late: the server took it away first. This one takes its place, already over.
        if let id = try? await Self.request(active.attributes, content, nil) {
            await Self.end(id, content, policy, at: .now)
        }
    }

    // MARK: ActivityKit

    // An `Activity` cannot go from one actor to another: it is found again by its id where it is needed.

    private nonisolated static func find(_ id: String) -> Activity<AnswerActivity>? {
        Activity<AnswerActivity>.activities.first { $0.id == id }
    }

    private nonisolated static func all() -> [Shown] {
        Activity<AnswerActivity>.activities.filter { $0.activityState != .dismissed }.map {
            Shown(id: $0.id, attributes: $0.attributes, state: $0.content.state, isActive: $0.activityState != .ended)
        }
    }

    /// Not on the main actor: it takes 30 ms, while the message that was just sent comes on the screen.
    @concurrent private nonisolated static func request(
        _ attributes: AnswerActivity, _ content: ActivityContent<AnswerState>, _ push: PushType?
    ) async throws -> String {
        try Activity.request(attributes: attributes, content: content, pushType: push).id
    }

    private nonisolated static func update(_ id: String, _ content: ActivityContent<AnswerState>) async {
        await find(id)?.update(content)
    }

    private nonisolated static func end(
        _ id: String, _ content: ActivityContent<AnswerState>?, _ policy: ActivityUIDismissalPolicy, at date: Date
    ) async {
        await find(id)?.end(content, dismissalPolicy: policy, timestamp: date)
    }

    nonisolated static func endAll() async {
        for activity in Activity<AnswerActivity>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private nonisolated static func tokens(of id: String) -> AsyncStream<String> {
        AsyncStream { continuation in
            let task = Task {
                if let activity = find(id) {
                    for await token in activity.pushTokenUpdates { continuation.yield(token.map { String(format: "%02x", $0) }.joined()) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Says nothing, and finishes when it is over.
    private nonisolated static func end(of id: String) -> AsyncStream<Never> {
        AsyncStream { continuation in
            let task = Task {
                if let activity = find(id) {
                    for await state in activity.activityStateUpdates where state == .ended || state == .dismissed { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
