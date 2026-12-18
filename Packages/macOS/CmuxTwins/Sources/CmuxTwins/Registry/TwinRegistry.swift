import Foundation

/// The contents of `twins.json`: `{ "twins": [ … ] }`.
public struct TwinRegistry: Codable, Sendable, Equatable {
    /// Registered twins in display order.
    public var twins: [TwinRegistryEntry]

    /// Creates a registry.
    public init(twins: [TwinRegistryEntry] = []) {
        self.twins = twins
    }

    /// Replaces the twin with the same id, or appends it.
    public mutating func upsert(_ entry: TwinRegistryEntry) {
        if let index = twins.firstIndex(where: { $0.id == entry.id }) {
            twins[index] = entry
        } else {
            twins.append(entry)
        }
    }

    /// Removes the twin with `id`.
    public mutating func remove(id: String) {
        twins.removeAll { $0.id == id }
    }
}
