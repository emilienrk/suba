import Foundation

/// The tokens that the agents consumed, which has nothing to do with how full a conversation is.
public struct UsageHistory: Codable, Equatable, Sendable {
    /// No count holds another one.
    public struct Row: Codable, Equatable, Sendable {
        /// « 2026-01-31 », where the server is.
        public var day: String
        /// Empty: agents that were deleted.
        public var agent: String
        public var backend: String
        /// Empty: the one that the CLI chose.
        public var model: String
        public var input: Int
        public var output: Int
        public var cacheRead: Int
        public var cacheWrite: Int
        /// At least this: the CLI did not tell it all.
        public var estimated: Bool
    }

    /// The last day.
    public var today: String
    public var rows: [Row]

    public struct Amount: Equatable, Sendable {
        /// With what the cache keeps of it.
        public var input = 0
        public var output = 0
        public var cacheRead = 0
        public var isEstimated = false

        /// Without what comes from the cache: it is read again with each request, and would hide all the rest.
        public var fresh: Int { input + output }

        fileprivate mutating func add(_ row: Row) {
            input += row.input + row.cacheWrite
            output += row.output
            cacheRead += row.cacheRead
            isEstimated = isEstimated || row.estimated
        }
    }

    public struct Period: Equatable, Sendable {
        public struct Share: Identifiable, Equatable, Sendable {
            /// That of the agent, or empty.
            public var id: String
            public var amount: Amount
        }

        /// Each day, even without any use.
        public var days: [String]
        public var amounts: [Amount]
        public var total: Amount
        /// The one that consumed most comes first.
        public var agents: [Share]
    }

    /// The last `count` days.
    public func last(_ count: Int) -> Period {
        let style = Date.ISO8601FormatStyle().year().month().day()  // in UTC, where each day has 24 hours
        guard let end = try? style.parse(today) else { return Period(days: [], amounts: [], total: Amount(), agents: []) }
        let days = (0..<count).reversed().map { end.addingTimeInterval(-86_400 * Double($0)).formatted(style) }
        var byDay: [String: Amount] = [:], byAgent: [String: Amount] = [:], total = Amount()
        let known = Set(days)
        for row in rows where known.contains(row.day) {
            byDay[row.day, default: Amount()].add(row)
            byAgent[row.agent, default: Amount()].add(row)
            total.add(row)
        }
        let shares = byAgent.map { Period.Share(id: $0.key, amount: $0.value) }
        return Period(days: days, amounts: days.map { byDay[$0] ?? Amount() }, total: total,
                      agents: shares.sorted { ($1.amount.fresh, $0.id) < ($0.amount.fresh, $1.id) })
    }
}
