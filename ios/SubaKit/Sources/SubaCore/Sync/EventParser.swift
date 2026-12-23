import Foundation

/// An event of the stream.
struct StreamEvent: Equatable, Sendable {
    var name: String
    var data: Data
    /// The revision of a `change`.
    var id: Int?
}

/// Cuts a stream of server-sent events, byte by byte. `AsyncBytes.lines` cannot do it: it skips the empty lines, which are
/// what ends an event.
struct EventParser {
    private var line: [UInt8] = []
    private var event = StreamEvent(name: "message", data: Data())
    private var hasData = false
    private var isAfterReturn = false

    /// The event that this byte ends, if there is one.
    mutating func add(_ byte: UInt8) -> StreamEvent? {
        defer { isAfterReturn = byte == UInt8(ascii: "\r") }
        switch byte {
        case UInt8(ascii: "\n") where isAfterReturn: return nil  // the end of the same line
        case UInt8(ascii: "\n"), UInt8(ascii: "\r"): return endLine()
        default:
            line.append(byte)
            return nil
        }
    }

    private mutating func endLine() -> StreamEvent? {
        defer { line.removeAll(keepingCapacity: true) }
        guard !line.isEmpty else {
            defer { (event, hasData) = (StreamEvent(name: "message", data: Data()), false) }
            return hasData ? event : nil
        }
        let colon = line.firstIndex(of: UInt8(ascii: ":")) ?? line.endIndex
        guard colon > 0 else { return nil }  // a comment, such as a ping
        var value = line[colon...].dropFirst()
        if value.first == UInt8(ascii: " ") { value = value.dropFirst() }
        switch String(decoding: line[..<colon], as: UTF8.self) {
        case "event": event.name = String(decoding: value, as: UTF8.self)
        case "id": event.id = Int(String(decoding: value, as: UTF8.self))
        case "data":
            if hasData { event.data.append(UInt8(ascii: "\n")) }
            event.data.append(contentsOf: value)
            hasData = true
        default: break
        }
        return nil
    }
}
