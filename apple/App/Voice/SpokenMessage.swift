import ActivityKit
import Observation
import OSLog
import SubaCore
import UIKit

/// The message that the Action button dictates, for a new conversation. The app may be closed, and the iPhone locked: its Live
/// Activity is then all there is to see. On the screen, `ListeningScreen` shows it.
@MainActor @Observable
final class SpokenMessage {
    static let shared = SpokenMessage()

    enum State: Equatable {
        case idle, opening, listening
        /// Five minutes went by, a call took the microphone, or the app died: the user sends or cancels.
        case waiting
        case sending
        case failed(Failure)
    }

    enum Failure {
        case notAllowed, busy, other
    }

    private(set) var state = State.idle
    private(set) var draft: SpokenDraft?

    @ObservationIgnored private let dictation = Voice.shared.dictation
    @ObservationIgnored private let recorder = Voice.shared.spoken
    @ObservationIgnored private let logger = Logger(subsystem: "suba", category: "dictation")
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var tidying: Task<Void, Never>?

    /// Who listens.
    var agent: Agent? {
        let client = AppModel.shared.client
        return draft?.agent.flatMap { client?.agent($0) } ?? client?.agents.first
    }

    /// This iPhone cannot write the language: a voice note leaves instead.
    var isVoice: Bool { draft?.isVoice ?? false }
    /// How loud the voice is, between 0 and 1.
    var height: Double { isVoice ? recorder.heights.last ?? 0 : dictation.height }
    /// Of the voice note.
    var seconds: Double { recorder.seconds }

    private init() {
        DictationAction.perform = { action in
            switch action {
            case .send: await SpokenMessage.shared.send()
            case .cancel: await SpokenMessage.shared.cancel()
            }
        }
    }

    /// Once there is a client: what the app had not sent when it died.
    func recover() {
        guard state == .idle else { return }
        draft = SpokenDraft.left(in: AppModel.folder)
        if let draft, draft.isVoice, !recorder.hasLeft(in: draft.conversation) {
            self.draft = nil
            SpokenDraft.forget(in: AppModel.folder)
        }
        guard let draft else { return tidying = Task { await Self.end(nil) } }
        state = draft.isLeaving ? .sending : .waiting
        tidying = Task {
            if draft.isLeaving { await deliver() } else { await Self.update(.waiting, shownText) }
        }
    }

    // MARK: What the user does

    /// The Action button. False when the app has to be on the screen: see `listenOnScreen`.
    func press(agent: String?) async -> Bool {
        let isOnScreen = UIApplication.shared.applicationState != .background
        switch state {
        case .opening, .listening: await send()
        case .waiting:
            // It may have been left there long ago. The user sees it before it goes.
            guard isOnScreen || Self.isShown else { return false }
            await send()
        case .sending: break
        case .idle, .failed:
            if isOnScreen { return await listen(to: agent) || AppModel.shared.client != nil }
            guard AppModel.shared.client != nil, ActivityAuthorizationInfo().areActivitiesEnabled,
                  await Dictation.isReady(Preferences.dictationLocale) else { return false }
            if await listen(to: agent) { return true }
            state = .idle
            return false
        }
        return true
    }

    /// iOS is opening the app.
    func listenOnScreen(agent: String?) async {
        if UIApplication.shared.applicationState != .active {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification).map({ _ in }) { break }
        }
        AppModel.shared.start()  // before the first unlock of the iPhone, it could not
        guard state == .idle else { return }
        await listen(to: agent)
    }

    func send() async {
        let isHearing = state == .opening || state == .listening
        guard isHearing || state == .waiting else { return }
        state = .sending
        draft?.isLeaving = true
        keep()
        await Self.update(.sending, shownText)
        if isVoice {
            // Whatever happens, it is on the disk: see `leave`.
            _ = try? await recorder.finish()
        } else if isHearing {
            let text = await dictation.stop()
            if !text.isEmpty { draft?.text = text }
            keep()
        }
        await deliver()
    }

    func cancel() async {
        guard state != .idle, state != .sending else { return }
        if state == .opening || state == .listening { dictation.cancel() }
        if let draft, draft.isVoice {
            recorder.cancel()
            recorder.discard(leftIn: draft.conversation)
        }
        forget()
        SpokenDraft.forget(in: AppModel.folder)
        await Self.end(nil)
    }

    // MARK: Listening

    /// False when it did not start: `state` says why.
    @discardableResult
    private func listen(to agent: String?) async -> Bool {
        await tidying?.value
        guard let client = AppModel.shared.client else { return false }
        let draft = SpokenDraft(agent: agent)
        (state, self.draft) = (.opening, draft)
        /// The user may send or cancel while it starts.
        func isOurs() -> Bool { state == .opening && self.draft?.message == draft.message }
        do {
            do {
                try await Self.show(DictationActivity(agent: self.agent?.name ?? "", avatar: self.agent?.avatar, startedAt: draft.startedAt))
            } catch where UIApplication.shared.applicationState != .background {}  // the screen is enough
            if isOurs() {
                do {
                    try await dictation.start(language: Preferences.dictationLocale, words: Vocabulary.words(client.agents.map(\.name)))
                } catch is Transcriber.Unavailable where isOurs() {
                    self.draft?.isVoice = true
                    keep()
                    try await record(in: draft.conversation)
                }
            }
        } catch {
            guard isOurs() else { return true }
            logger.notice("it does not listen: \(error)")
            forget()
            SpokenDraft.forget(in: AppModel.folder)
            state = .failed(Failure(error))
            await Self.end(nil)
            return false
        }
        guard isOurs() else {
            if state == .idle { await Self.end(nil) }
            return true
        }
        state = .listening
        following = Task { if isVoice { await followVoice() } else { await follow() } }
        return true
    }

    private func record(in conversation: String) async throws {
        guard ![.starting, .recording].contains(Voice.shared.recorder.state) else { throw VoiceError.busy }
        do {
            try await recorder.start(in: conversation)
        } catch VoiceError.justAllowed {
            try await recorder.start(in: conversation)
        }
    }

    private func followVoice() async {
        let limiting = Task { [recorder] in if (try? await Task.sleep(for: Dictation.limit)) != nil { recorder.pause() } }
        defer { limiting.cancel() }
        for await now in Observations({ [recorder] in recorder.state }) where now != .recording { break }
        // It stopped by itself, or with a call.
        guard !Task.isCancelled, state == .listening else { return }
        state = .waiting
        await Self.update(.waiting, shownText, isLoud: true)
    }

    private func follow() async {
        for await (heard, text) in Observations({ [dictation] in (dictation.state, dictation.text.text) }) {
            guard !Task.isCancelled, draft != nil else { return }
            if !text.isEmpty, text != draft?.text {
                draft?.text = text
                keep()
            }
            if heard == .idle { break }
            if state == .listening { await Self.update(.listening, text) }
        }
        // It stopped by itself.
        guard !Task.isCancelled, state == .listening, let draft else { return }
        if draft.text.isEmpty {
            forget()
            await Self.end(.silent)
        } else {
            state = .waiting
            await Self.update(.waiting, draft.text, isLoud: true)
        }
    }

    /// Alone when the iPhone is locked: `wake` opens the connection, and gives to iOS what could not leave.
    private func deliver() async {
        await AppModel.shared.wake { outside in await self.leave(by: outside.client) }
        guard state == .sending else { return }
        state = .waiting  // there is no room left on the iPhone
        draft?.isLeaving = false
        keep()
        await Self.update(.waiting, shownText)
    }

    private func leave(by client: Client) async {
        guard let draft else { return }
        var note: VoiceNote?
        do {
            if draft.isVoice { note = try await recorder.note(leftIn: draft.conversation) }
            try client.send(draft, with: note, from: AppModel.folder)
        } catch {
            return logger.error("it does not leave: \(error)")
        }
        let isSilent = draft.text.isEmpty && note == nil
        forget()
        await Self.end(isSilent ? .silent : .sent)
        if !isSilent, UIApplication.shared.applicationState == .active {
            AppModel.shared.router.open(conversation: draft.conversation)
        }
    }

    private func keep() {
        try? draft?.keep(in: AppModel.folder)
    }

    private func forget() {
        following?.cancel()
        (state, draft, following) = (.idle, nil, nil)
    }

    // MARK: ActivityKit

    private typealias Phase = DictationActivity.ContentState.Phase

    private var shownText: String { isVoice ? String(localized: "Un vocal, sans texte") : draft?.text ?? "" }

    /// What fits on three lines.
    private nonisolated static let shown = 130
    /// How long the end stays on the lock screen.
    private nonisolated static let leftFor: TimeInterval = 4

    private nonisolated static var isShown: Bool {
        Activity<DictationActivity>.activities.contains { [.active, .stale].contains($0.activityState) }
    }

    /// Past its date, the app is dead: it would have said that it stopped listening. The buttons still work.
    private nonisolated static func content(_ phase: Phase, _ text: String, since start: Date) -> ActivityContent<DictationActivity.ContentState> {
        let date = phase == .listening ? start + Double(Dictation.limit.components.seconds) + 30 : nil
        return ActivityContent(state: .init(phase: phase, text: text.ending(atMost: shown)), staleDate: date, relevanceScore: 100)
    }

    @concurrent private nonisolated static func show(_ attributes: DictationActivity) async throws {
        await end(nil)
        _ = try Activity.request(attributes: attributes, content: content(.listening, "", since: attributes.startedAt))
    }

    private nonisolated static func update(_ phase: Phase, _ text: String, isLoud: Bool = false) async {
        let alert = isLoud ? AlertConfiguration(title: "Je n’écoute plus", body: "Envoie ce que tu as dit, ou annule.", sound: .default) : nil
        for activity in Activity<DictationActivity>.activities {
            await activity.update(content(phase, text, since: activity.attributes.startedAt), alertConfiguration: alert)
        }
    }

    /// At once without a phase.
    private nonisolated static func end(_ phase: Phase?) async {
        for activity in Activity<DictationActivity>.activities {
            let last = phase.map { content($0, activity.content.state.text, since: activity.attributes.startedAt) }
            await activity.end(last, dismissalPolicy: last == nil ? .immediate : .after(.now + leftFor))
        }
    }
}

extension SpokenMessage.Failure {
    init(_ error: any Error) {
        self = switch error {
        case VoiceError.notAllowed: .notAllowed
        case VoiceError.busy: .busy
        default: .other
        }
    }
}
