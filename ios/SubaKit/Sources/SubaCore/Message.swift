import Foundation

/// A message of a conversation, with the names of `docs/api.md`.
public struct Message: Identifiable, Equatable, Sendable {
    public enum Role: String, Sendable { case user, agent }
    public enum Status: String, Sendable { case waiting, queued, running, done, stopped, failed, interrupted }

    public let id: String
    public var position: Int
    public var role: Role
    public var status: Status
    public var text: String

    public init(id: String, position: Int, role: Role, status: Status = .done, text: String) {
        self.id = id
        self.position = position
        self.role = role
        self.status = status
        self.text = text
    }
}
