import Darwin
import Foundation

/// The registry's persistence: `twins.json`, mode 600, written atomically.
///
/// Reads refuse a file that is a symlink or readable by group or others, so
/// a registry planted by another account cannot redirect the app to another
/// runtime directory or node binary.
///
/// ```swift
/// let store = TwinRegistryStore(fileURL: location.registryURL)
/// var registry = try await store.load()
/// registry.upsert(entry)
/// try await store.save(registry)
/// ```
public actor TwinRegistryStore {
    /// The `twins.json` file.
    public nonisolated let fileURL: URL
    private let writer: SecureFileWriter

    /// Creates a store.
    ///
    /// - Parameters:
    ///   - fileURL: The registry file; its directory is created with mode 700 on first save.
    ///   - writer: The atomic writer.
    public init(fileURL: URL, writer: SecureFileWriter = SecureFileWriter()) {
        self.fileURL = fileURL
        self.writer = writer
    }

    /// Loads the registry; a missing file is an empty registry.
    ///
    /// - Throws: ``TwinRegistryError`` when the file is unsafe or malformed.
    public func load() throws -> TwinRegistry {
        var info = stat()
        guard lstat(fileURL.path, &info) == 0 else {
            if errno == ENOENT { return TwinRegistry() }
            throw TwinRegistryError.unreadable(String(cString: strerror(errno)))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw TwinRegistryError.notRegularFile }
        guard info.st_uid == getuid() else { throw TwinRegistryError.wrongOwner }
        guard (info.st_mode & 0o077) == 0 else { throw TwinRegistryError.permissionsTooOpen(Int(info.st_mode & 0o777)) }
        let data: Data
        do { data = try Data(contentsOf: fileURL) } catch { throw TwinRegistryError.unreadable(String(describing: error)) }
        let registry: TwinRegistry
        do { registry = try JSONDecoder().decode(TwinRegistry.self, from: data) } catch { throw TwinRegistryError.malformed }
        for entry in registry.twins where !entry.validate().isEmpty {
            throw TwinRegistryError.invalidEntry(entry.id)
        }
        return registry
    }

    /// Writes the registry atomically with mode 600.
    ///
    /// - Throws: ``TwinRegistryError/invalidEntry(_:)`` before writing anything when an entry is invalid,
    ///   or a ``SecureFileError``.
    public func save(_ registry: TwinRegistry) throws {
        for entry in registry.twins where !entry.validate().isEmpty {
            throw TwinRegistryError.invalidEntry(entry.id)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(registry)
        data.append(0x0A)
        try writer.write(data, to: fileURL)
    }
}

/// Why the registry could not be loaded or saved.
public enum TwinRegistryError: Error, Equatable, Sendable {
    /// The file exists but is not a regular file (e.g. a symlink).
    case notRegularFile
    /// The file belongs to another account.
    case wrongOwner
    /// The file is readable or writable by group or others (mode shown in octal).
    case permissionsTooOpen(Int)
    /// The file could not be read.
    case unreadable(String)
    /// The file is not the expected JSON.
    case malformed
    /// An entry failed validation.
    case invalidEntry(String)
}
