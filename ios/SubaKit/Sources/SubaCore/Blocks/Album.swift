import Foundation

/// How pictures are laid out, and which ones go together.
public enum Album {
    /// The others are behind a « +3 » on the last one.
    public static let most = 9

    /// How many pictures each line has: two or three, never one alone under others.
    public static func lines(_ count: Int) -> [Int] {
        let count = min(count, most)
        guard count > 1 else { return count == 1 ? [1] : [] }
        let pairs = [0, 2, 1][count % 3]
        return Array(repeating: 2, count: pairs) + Array(repeating: 3, count: (count - 2 * pairs) / 3)
    }

    /// Pictures sent one after the other make one album: an agent sends them in as many messages. Every message is in one
    /// group, and the order stays.
    public static func groups(_ messages: [Message]) -> [[Message]] {
        messages.reduce(into: []) { groups, message in
            if let last = groups.last?.last, last.isOnlyPictures, message.isOnlyPictures, last.role == message.role,
               message.createdAt.timeIntervalSince(last.createdAt) < 300 {
                groups[groups.count - 1].append(message)
            } else {
                groups.append([message])
            }
        }
    }
}

extension Message {
    var isOnlyPictures: Bool {
        !files.isEmpty && files.allSatisfy { $0.kind == .image } && text.isEmpty && (shared ?? "").isEmpty && blocks.isEmpty
            && kind == .chat && failure == nil
    }
}
