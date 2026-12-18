import Foundation

/// Who may run a gatekeeper command: `"*"`, `"initiator"`, or a list of people.
public enum TwinCommandRule: Sendable, Equatable, Hashable {
    /// Everyone on a whitelisted channel.
    case everyone
    /// Only whoever started the task.
    case initiator
    /// These people (keys or identities).
    case people([String])

    init(json: JSONValue?) {
        switch json {
        case .string("*"): self = .everyone
        case .string("initiator"): self = .initiator
        case .array(let items): self = .people(items.compactMap(\.stringValue))
        default: self = .people([])
        }
    }

    var json: JSONValue {
        switch self {
        case .everyone: return .string("*")
        case .initiator: return .string("initiator")
        case .people(let list): return .array(list.map(JSONValue.string))
        }
    }
}

/// One person: key, display name and channel identities.
public struct TwinPersonDraft: Sendable, Equatable, Hashable, Identifiable {
    /// Stable row id for SwiftUI (not written).
    public var id = UUID()
    /// The key in `people`.
    public var key: String
    /// Display name.
    public var name: String
    /// Identities like `levelup:0x…`, `api:tank`, `telegram:123`.
    public var ids: [String]

    /// Creates a person.
    public init(key: String, name: String, ids: [String]) {
        self.key = key
        self.name = name
        self.ids = ids
    }

    public static func == (lhs: TwinPersonDraft, rhs: TwinPersonDraft) -> Bool {
        lhs.key == rhs.key && lhs.name == rhs.name && lhs.ids == rhs.ids
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(name)
        hasher.combine(ids)
    }
}

/// A research repository: name, local checkout path.
public struct TwinResearchRepoDraft: Sendable, Equatable, Hashable, Identifiable {
    /// Row id (not written).
    public var id = UUID()
    /// Repo name as used in commands.
    public var name: String
    /// Local path.
    public var path: String

    /// Creates a row.
    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    public static func == (lhs: TwinResearchRepoDraft, rhs: TwinResearchRepoDraft) -> Bool {
        lhs.name == rhs.name && lhs.path == rhs.path
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(path)
    }
}
