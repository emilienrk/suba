import OSLog
import SubaCore
import UIKit
import UserNotifications
import WidgetKit

/// What the app does out of its screens, for as long as this iPhone is paired: its notifications, its badge and its Live
/// Activities.
@MainActor
final class Outside {
    let client: Client
    let registration: Registration
    let activities: Activities
    let phone: PhoneTool
    let requests: Requests
    private let replies: Replies
    private var followers: [Task<Void, Never>] = []
    /// Something has changed since the widget was last drawn.
    private var isWidgetOld = false

    init(_ client: Client) {
        self.client = client
        registration = Registration(client)
        activities = Activities(client)
        replies = Replies(client, folder: AppModel.folder)
        phone = PhoneTool(client, replies, folder: AppModel.folder)
        requests = Requests(client, replies)
        client.onSend = { conversation in
            // From a notification, there is nobody to ask, and iOS lets no activity begin.
            guard UIApplication.shared.applicationState != .background else { return }
            Task { await Registration.askPermission() }
            Task { await AppModel.shared.wake { await $0.activities.start(conversation) } }
        }
        client.onQuotas = { WidgetCenter.shared.reloadTimelines(ofKind: QuotaGlance.kind) }
        followers = [
            Task { [weak self, client] in for await _ in client.store.changes() { await self?.refresh() } },
            Task { [weak self] in
                for await shown in Observations({ AppModel.shared.router.shown }) {
                    guard let shown else { continue }
                    self?.activities.follow(shown)
                    await self?.withdraw(shown)
                }
            },
        ]
    }

    /// This iPhone is not paired any more: nothing of what the server said stays outside of the app either.
    func close() {
        for follower in followers { follower.cancel() }
        (client.onSend, client.onQuotas) = (nil, nil)
        registration.close()
        activities.close()
        phone.close()
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.setBadgeCount(0)
    }

    // MARK: What is left to say

    /// After each change of the database.
    func refresh() async {
        replies.settle()
        isWidgetOld = true
        if client.tidyGlance() { drawWidget() }
        // Before it is connected, what this iPhone knows may be older than what the last notification said.
        if client.isConnected, let unread = try? client.store.unread() { try? await UNUserNotificationCenter.current().setBadgeCount(unread) }
        let delivered = await Self.delivered()
        let theirs = delivered.filter { $0.problem == nil }, settled = (try? client.store.settled(among: theirs.map(\.notice))) ?? []
        var gone = theirs.filter { settled.contains($0.notice) }.map(\.id)
        for one in delivered {
            guard let item = one.item else { continue }
            switch client.store.fate(of: item) {
            case .waiting: break
            case .refused where one.problem != .refused: tell(.refused, one.notice, item: item)
            case .refused: break
            case .sent, .closed: gone.append(one.id)
            }
        }
        if !gone.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone) }
    }

    /// Once it can be seen: iOS counts the times that it is drawn again, and it asks the server by itself.
    func drawWidget() {
        guard isWidgetOld else { return }
        isWidgetOld = false
        WidgetCenter.shared.reloadTimelines(ofKind: Glance.widget)
    }

    /// Something was read, answered or deleted on another device. `wake` looks at the notifications after this.
    func catchUp(to revision: Int) async {
        guard await client.store.reaches(.seconds(15), { $0.knows(revision) }) else { return }
        for conversation in await Set(Self.delivered().map(\.notice.conversation)) { try? await client.sync.fill(conversation) }
    }

    /// The conversation is on the screen. A locked one is not read before it is unlocked: `refresh` sees it.
    private func withdraw(_ conversation: String) async {
        guard (try? client.store.conversation(conversation))?.locked != true else { return }
        let ids = await Self.delivered().filter { $0.notice.conversation == conversation }.map(\.id)
        if !ids.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
    }

    private struct Delivered: Sendable {
        var id: String
        var notice: Notice
        /// One of ours: what waited in the outbox when it was shown.
        var item: String?
        var problem: Problem?
    }

    private nonisolated static func delivered() async -> [Delivered] {
        await UNUserNotificationCenter.current().deliveredNotifications().compactMap { notification in
            let content = notification.request.content
            guard let notice = Notice(category: content.categoryIdentifier, content.userInfo) else { return nil }
            return Delivered(id: notification.request.identifier, notice: notice, item: content.userInfo["item"] as? String,
                             problem: (content.userInfo["problem"] as? String).flatMap(Problem.init))
        }
    }

    // MARK: What the user does

    func press(_ button: Notice.Button, _ typed: String?, _ notice: Notice) async {
        switch button {
        case .reply:
            guard let typed, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if notice.category == .question, let block = notice.block {
                settle(await replies.answer(.text(typed), to: block, of: notice.message, in: notice.conversation), notice)
            } else {
                settle(await replies.send(typed, to: notice.conversation, agent: notice.agent), notice)
                await replies.markRead(notice.message, in: notice.conversation)
            }
        case .option(let place):
            guard let block = notice.block else { return }
            settle(await replies.answer(.option(place), to: block, of: notice.message, in: notice.conversation), notice)
        case .read: await replies.markRead(notice.message, in: notice.conversation)
        case .retry:
            do {
                try await client.api.retry(notice.message)
            } catch let error as APIError where error.code == .conflict {  // it runs again already
            } catch {
                tell(.notRetried, notice)
            }
        case .accept, .refuse: await phone.settle(button == .accept, notice) { self.tell($0, notice) }
        case .open: break
        }
    }

    /// The question of a Live Activity.
    func choose(_ option: Int, of block: String, in conversation: String, message: String) async {
        guard let notice = Notice(category: "", ["conversation": conversation, "message": message]) else { return }
        settle(await replies.answer(.option(option), to: block, of: message, in: conversation), notice)
    }

    func stop(_ conversation: String, message: String) async {
        do {
            try await activities.stop(conversation) { try await self.replies.stop(conversation) }
        } catch {
            Notice(category: "", ["conversation": conversation, "message": message]).map { tell(.notStopped, $0) }
        }
    }

    func resume(_ conversation: String, message: String) async {
        do {
            try await client.api.resume(message)
            await activities.clear(conversation)
            await activities.start(conversation)
        } catch {
            Notice(category: "", ["conversation": conversation, "message": message]).map { tell(.notResumed, $0) }
        }
    }

    // MARK: Problems

    enum Problem: String, Sendable {
        case waiting, refused, closed, notRetried, notStopped, notResumed
        case notAdded, notToldRefusal, onlyInTheApp

        var words: String {
            switch self {
            case .waiting: String(localized: "Ta réponse n’est pas encore partie. Elle partira toute seule.")
            case .refused: String(localized: "Le serveur n’a pas voulu de ta réponse. Ouvre la discussion pour réessayer.")
            case .closed: String(localized: "L’agent n’attend plus cette réponse.")
            case .notRetried: String(localized: "Pas relancé : le serveur est injoignable.")
            case .notStopped: String(localized: "Pas arrêté : le serveur est injoignable. L’agent travaille peut-être encore.")
            case .notResumed: String(localized: "Pas repris. Ouvre la discussion pour voir où elle en est.")
            case .notAdded: String(localized: "Rien n’a été ajouté : le serveur est injoignable.")
            case .notToldRefusal: String(localized: "Ton refus n’est pas parti : le serveur est injoignable.")
            case .onlyInTheApp: String(localized: "Ouvre la discussion pour répondre à cette demande.")
            }
        }

        /// The same buttons again: nothing else remembers what was to be done.
        func category(_ former: Notice.Category?) -> Notice.Category? {
            switch self {
            case .notRetried: .failure
            case .notAdded: .phone
            case .notToldRefusal: former
            default: nil
            }
        }
    }

    private func settle(_ fate: Replies.Fate, _ notice: Notice) {
        switch fate {
        case .sent: break
        case .waiting(let item): tell(.waiting, notice, item: item)
        case .refused(let item): tell(.refused, notice, item: item)
        case .closed: tell(.closed, notice)
        }
    }

    /// The user has left: only a notification can say it.
    private func tell(_ problem: Problem, _ notice: Notice, item: String? = nil) {
        let content = UNMutableNotificationContent(), agent = notice.agent.flatMap(client.agent)
        content.title = agent?.name ?? "Suba"
        content.body = problem.words
        content.threadIdentifier = notice.conversation
        content.categoryIdentifier = problem.category(notice.category)?.rawValue ?? ""
        content.sound = .default
        content.userInfo = notice.info.merging(["problem": problem.rawValue, "item": item].compactMapValues(\.self)) { $1 }
        let shown = agent.map { content.withFace(of: $0.id, $0.avatar, in: notice.conversation) } ?? content
        let request = UNNotificationRequest(identifier: item ?? "\(notice.message)-\(problem.rawValue)", content: shown, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
