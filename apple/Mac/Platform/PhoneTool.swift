import SubaCore

/// The reminders, the calendar and the position are those of the iPhone, which answers. A Mac that answered too would do it twice.
enum PhoneTool {
    @MainActor static func perform(_ block: Block, of message: String, in conversation: String) async throws { throw CancellationError() }
}
