import SubaCore

/// What an agent asks of this iPhone, when the user answers from the notification.
@MainActor
enum PhoneRequests {
    /// The way in for the part that has the calendar and the reminders. It sets this once, at launch: does what is asked, with the
    /// app in the background, and returns what the agent is told, `.result` or `.error`. Null: the user is sent to the app.
    static var perform: ((Block.PhoneRequest) async -> BlockAnswer)?

    static func settle(_ isAccepted: Bool, _ notice: Notice, _ client: Client, _ replies: Replies, _ tell: (Outside.Problem) -> Void) async {
        guard let block = notice.block else { return }
        do {
            guard isAccepted else {
                _ = try await client.api.answer(block, .refused)
                return
            }
            // Never from the notification, whose words may be cut. Without the server, nothing is done.
            let request = try await replies.request(block, of: notice.message, in: notice.conversation)
            guard request.isDoneWithoutOpening, let perform else { return tell(.onlyInTheApp) }
            // Once it is done, the server has to know, even much later: hence the outbox. Otherwise the agent would ask again.
            _ = await replies.answer(await perform(request), to: block, of: notice.message, in: notice.conversation)
        } catch let error as APIError where error.code == .conflict || error.code == .notFound {
            if isAccepted { tell(.closed) }
        } catch {
            tell(isAccepted ? .notAdded : .notToldRefusal)
        }
    }
}
