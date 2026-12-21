import Foundation

/// Loosely typed JSON. Module responses vary between authors, so the engine
/// reads them through this instead of failing on the first unexpected field.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null; return }
        if let value = try? box.decode(Bool.self) { self = .bool(value); return }
        if let value = try? box.decode(Double.self) { self = .number(value); return }
        if let value = try? box.decode(String.self) { self = .string(value); return }
        if let value = try? box.decode([JSONValue].self) { self = .array(value); return }
        self = .object(try box.decode([String: JSONValue].self))
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .null: try box.encodeNil()
        case .bool(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .string(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        }
    }

    public static func parse(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    public subscript(_ key: String) -> JSONValue? {
        guard case .object(let fields) = self, let value = fields[key], value != .null else { return nil }
        return value
    }

    public var array: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let fields) = self { return fields }
        return nil
    }

    /// Trimmed, non-empty text. Whole numbers are written without a decimal part.
    public var text: String? {
        switch self {
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .number(let value):
            return value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        default:
            return nil
        }
    }

    public var number: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value):
            if let direct = Double(value.trimmingCharacters(in: .whitespaces)) { return direct }
            guard let range = value.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
            return Double(value[range])
        default: return nil
        }
    }

    public var bool: Bool? {
        switch self {
        case .bool(let value): return value
        case .number(let value): return value != 0
        case .string(let value):
            switch value.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    public func first(_ keys: String...) -> JSONValue? {
        for key in keys { if let value = self[key] { return value } }
        return nil
    }

    public func text(_ keys: String...) -> String? {
        for key in keys { if let value = self[key]?.text { return value } }
        return nil
    }

    public func stringMap() -> [String: String] {
        guard let fields = object else { return [:] }
        return fields.compactMapValues(\.text)
    }
}
