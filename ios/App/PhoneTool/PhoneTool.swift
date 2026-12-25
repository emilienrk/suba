import SubaCore
import UIKit

/// What the agents ask of this iPhone: its reminders, its calendar, its position. The card of a conversation and the buttons of a
/// notification both come here. What is only read needs nobody: it is done as soon as the app is open.
@MainActor @Observable
final class PhoneTool {
    @ObservationIgnored private let client: Client
    @ObservationIgnored private let replies: Replies
    @ObservationIgnored private let organizer = Organizer()
    @ObservationIgnored private let errands: Errands
    @ObservationIgnored private var followers: [Task<Void, Never>] = []
    /// The requests that were read since the app started.
    @ObservationIgnored private var read: Set<String> = []
    private var asked: [AskedOfPhone] = []
    private var isActive = UIApplication.shared.applicationState == .active

    init(_ client: Client, _ replies: Replies, folder: URL) {
        self.client = client
        self.replies = replies
        errands = Errands(organizer, folder: folder)
        func follow(_ name: Notification.Name, _ isActive: Bool) -> Task<Void, Never> {
            Task { [weak self] in
                // An app that has just started may have become active before this began.
                self?.isActive = UIApplication.shared.applicationState == .active
                for await _ in NotificationCenter.default.notifications(named: name).map({ _ in }) { self?.isActive = isActive }
            }
        }
        followers = [
            follow(UIApplication.didBecomeActiveNotification, true), follow(UIApplication.willResignActiveNotification, false),
            Task { [weak self, store = client.store] in
                do { for try await asked in store.phoneRequests() { self?.asked = asked } } catch {}
            },
            Task { [weak self] in
                for await due in Observations({ [weak self] in self?.due ?? [] }) {
                    for one in due where self?.read.insert(one.id).inserted == true { Task { await self?.read(one) } }
                }
            },
        ]
    }

    func close() {
        for follower in followers { follower.cancel() }
    }

    // MARK: What the user approved

    /// For `BlockActions.perform`. It throws when nothing was done and the user may approve again: there is no connection, or the
    /// position was not found. Otherwise the answer is in the outbox, even when iOS does not let the app do it.
    static func perform(_ block: Block, of message: String, in conversation: String) async throws {
        guard let phone = Notifications.shared.follow()?.phone else { throw CancellationError() }
        // The server is asked again: another iPhone may just have done it.
        let request = try await phone.replies.request(block.id, of: message, in: conversation)
        let answer = try await phone.answer(request, block.id)
        try phone.client.answer(block.id, in: conversation, answer)
    }

    /// From the notification, the app may be closed.
    func settle(_ isAccepted: Bool, _ notice: Notice, _ tell: (Outside.Problem) -> Void) async {
        guard let block = notice.block else { return }
        do {
            guard isAccepted else {
                _ = try await client.api.answer(block, .refused)
                return
            }
            // Never from the notification, whose words may be cut. Without the server, nothing is done.
            let request = try await replies.request(block, of: notice.message, in: notice.conversation)
            guard request.isDoneWithoutOpening, !Organizer.isUndecided(request) else { return tell(.onlyInTheApp) }
            // Once it is done, the server has to know, even much later: hence the outbox. Otherwise the agent would ask again.
            _ = await replies.answer(try await answer(request, block), to: block, of: notice.message, in: notice.conversation)
        } catch let error as APIError where error.code == .conflict || error.code == .notFound {
            if isAccepted { tell(.closed) }
        } catch {
            tell(isAccepted ? .notAdded : .notToldRefusal)
        }
    }

    private func answer(_ request: Block.PhoneRequest, _ block: String) async throws -> BlockAnswer {
        do {
            switch request.action {
            case .addReminder, .changeReminder, .completeReminder, .deleteReminder, .addEvent: return try await errands.add(request, for: block)
            case .listReminders, .listEvents: return .result(try await organizer.read(request))
            case .location: return .result(try await Locator().position())
            case .unknown: return .error("This version of the app does not know this action.")
            }
        } catch let problem as PhoneProblem {
            return problem.answer
        }
    }

    // MARK: What is only read

    private var due: [AskedOfPhone] {
        // Without a connection, it may have been answered elsewhere.
        client.isConnected && isActive ? asked.filter(\.request.isReading) : []
    }

    private func read(_ one: AskedOfPhone) async {
        guard let answer = try? await answer(one.request, one.id) else { return }
        try? client.answer(one.id, in: one.conversation, answer)
    }
}
