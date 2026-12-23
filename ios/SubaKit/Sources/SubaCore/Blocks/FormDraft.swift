import Foundation

/// A form being filled in: what its fields hold, and the answer that they make.
public struct FormDraft: Equatable, Sendable {
    public enum Problem: Equatable, Sendable { case missing, notANumber }

    public let fields: [Block.Form.Field]
    private var held: [String: JSON] = [:]

    public init(_ form: Block.Form, locale: Locale = .current) {
        fields = form.fields
        for field in fields { held[field.id] = field.beginning(locale) }
    }

    /// As its control has it: a number is the text that was typed, a date is `2026-12-24`, and a time is `18:30`.
    public subscript(_ field: Block.Form.Field) -> JSON {
        get { held[field.id] ?? .null }
        set { held[field.id] = newValue }
    }

    public func problem(of field: Block.Form.Field) -> Problem? {
        if field.type == .number, let text = self[field].string, !text.trimmed.isEmpty, Self.number(text) == nil { return .notANumber }
        return field.required && value(of: field) == nil ? .missing : nil
    }

    /// Null while a field has a problem. What is empty is left out.
    public var answer: BlockAnswer? {
        guard fields.allSatisfy({ problem(of: $0) == nil }) else { return nil }
        return .values(Dictionary(fields.compactMap { field in value(of: field).map { (field.id, $0) } }) { $1 })
    }

    private func value(of field: Block.Form.Field) -> JSON? {
        let value = self[field]
        guard let text = value.string?.trimmed else { return value.isEmpty ? Optional.none : value }  // `nil` would be a JSON null
        if field.type == .number { return Self.number(text).map(JSON.number) }
        return text.isEmpty ? Optional.none : .string(text)
    }

    /// `1 250,5` and `1250.5`, but not all that `Double` accepts, such as `nan` or `0x10`.
    static func number(_ text: String) -> Double? {
        let text = text.filter { !$0.isWhitespace }.replacing(",", with: ".").replacing("−", with: "-")
        guard text.wholeMatch(of: /[+-]?(\d+\.?\d*|\.\d+)/) != nil, let number = Double(text), number.isFinite else { return nil }
        return number
    }
}

extension Block.Form.Field {
    /// What it holds at first, if the agent gave something that its control can show.
    fileprivate func beginning(_ locale: Locale) -> JSON {
        switch type {
        case .toggle: return .bool(value?.bool ?? false)
        case .number: return .string(value?.number.map { $0.plain(locale) } ?? value?.string ?? "")
        case .choice: return value?.string.flatMap { options.contains($0) ? .string($0) : nil } ?? .null
        case .choices:
            let chosen = value?.array?.compactMap(\.string) ?? value?.string.map { [$0] } ?? []
            return .array(options.filter(chosen.contains).map(JSON.string))
        case .date: return value?.string.flatMap { Moment($0) }.map { .string(Moment.day($0.date)) } ?? .null
        case .time:
            let moment = value?.string.flatMap { Moment(time: $0) ?? Moment($0) }
            return moment.map { .string(Moment.time($0.date)) } ?? .null
        case .text, .longText, .unknown: return .string(value?.string ?? value?.number.map { $0.plain(locale) } ?? "")
        }
    }

    /// What was answered, for a form that is closed.
    public func words(_ value: JSON?, _ words: DateWords = DateWords()) -> String {
        let locale = words.calendar.locale ?? .current
        return switch value {
        case .bool(let isOn): isOn ? String(localized: "Oui", bundle: .module) : String(localized: "Non", bundle: .module)
        case .number(let number): number.formatted(.number.precision(.fractionLength(0...6)).locale(locale))
        case .array(let items) where !items.isEmpty: items.compactMap(\.string).joined(separator: ", ")
        case .string(let text) where type == .date: Moment(text).map { words.day($0.date) } ?? text
        case .string(let text) where type == .time: Moment(time: text).map { words.time($0.date) } ?? text
        case .string(let text) where !text.isEmpty: text
        default: "–"
        }
    }
}

extension Double {
    /// As one would type it.
    fileprivate func plain(_ locale: Locale) -> String {
        formatted(.number.grouping(.never).precision(.fractionLength(0...10)).locale(locale))
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
