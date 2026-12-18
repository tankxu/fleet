import Foundation

/// An arbitrary JSON value that round-trips without losing fields.
///
/// The gatekeeper's `config.json` carries many keys the admin UI does not
/// edit (timeouts, egress rules, rate limits). Holding the document as a
/// ``JSONValue`` tree lets the editor change the fields it knows and write
/// every other field back unchanged. API responses are decoded the same way,
/// so a field the other side adds or renames degrades to "not shown" instead
/// of a decode failure.
public enum JSONValue: Sendable, Equatable, Codable {
    /// `null`.
    case null
    /// `true` / `false`.
    case bool(Bool)
    /// Any JSON number.
    case number(Double)
    /// A string.
    case string(String)
    /// An array.
    case array([JSONValue])
    /// An object. Key order is not preserved; output is written with sorted keys.
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Integers stay integers in the written file (ports, counts, ms).
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Parses JSON bytes.
    ///
    /// - Parameter data: UTF-8 JSON.
    /// - Returns: The parsed tree.
    /// - Throws: When `data` is not valid JSON.
    public static func parse(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Serializes the tree as pretty-printed JSON with sorted keys and a trailing newline.
    public func serialized() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    /// The member named `key` when this is an object.
    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    /// The string payload, if this is a string.
    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// The boolean payload, if this is a boolean.
    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// The numeric payload, if this is a number.
    public var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    /// The numeric payload as an integer, if this is an integral number.
    public var intValue: Int? {
        guard case .number(let value) = self, value.rounded() == value, abs(value) < 9e15 else { return nil }
        return Int(value)
    }

    /// The elements, if this is an array.
    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    /// The members, if this is an object.
    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// The value at a dotted path such as `"telegram.webhook.port"`.
    public func value(at path: String) -> JSONValue? {
        var current: JSONValue? = self
        for key in path.split(separator: ".") {
            current = current?[String(key)]
        }
        return current
    }

    /// Returns a copy with `newValue` stored at the dotted `path`, creating objects on the way.
    ///
    /// Passing `nil` removes the key.
    public func setting(_ newValue: JSONValue?, at path: String) -> JSONValue {
        let keys = path.split(separator: ".").map(String.init)
        return Self.set(newValue, keys: keys[...], in: self)
    }

    private static func set(_ newValue: JSONValue?, keys: ArraySlice<String>, in node: JSONValue) -> JSONValue {
        guard let key = keys.first else { return newValue ?? .null }
        var object = node.objectValue ?? [:]
        if keys.count == 1 {
            object[key] = newValue
        } else {
            object[key] = set(newValue, keys: keys.dropFirst(), in: object[key] ?? .object([:]))
        }
        return .object(object)
    }

    /// A display string for a scalar, or compact JSON for containers.
    public var displayText: String {
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .number: return intValue.map(String.init) ?? String(doubleValue ?? 0)
        case .string(let value): return value
        case .array, .object:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }

    /// Interprets a number as a timestamp (ms or s since 1970) or a string as ISO 8601.
    public var dateValue: Date? {
        switch self {
        case .number(let value):
            return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
        case .string(let value):
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        default:
            return nil
        }
    }
}
