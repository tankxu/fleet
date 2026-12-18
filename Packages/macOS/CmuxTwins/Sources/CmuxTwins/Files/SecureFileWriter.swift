import Darwin
import Foundation

/// Writes owner-only (mode 600) files atomically: temp file in the same
/// directory, `fsync`, then `rename` over the destination.
///
/// A reader never sees a half-written file and the bytes are never visible
/// with wider permissions, because the temp file is created with `O_EXCL`
/// and mode 600 from the first byte. The temp name is unique per write, so
/// two writers cannot share one.
///
/// ```swift
/// let writer = SecureFileWriter()
/// try writer.write(data, to: registryURL)
/// ```
public struct SecureFileWriter: Sendable {
    /// Creates a writer.
    public init() {}

    /// Atomically writes `data` to `url` with mode 600.
    ///
    /// - Parameters:
    ///   - data: The complete new contents.
    ///   - url: The destination file.
    ///   - createDirectory: Creates a missing parent directory with mode 700.
    /// - Throws: ``SecureFileError`` on any I/O failure; the destination is then unchanged.
    public func write(_ data: Data, to url: URL, createDirectory: Bool = true) throws {
        let temp = try writeTemporary(data, besides: url, createDirectory: createDirectory)
        do {
            try install(temp, at: url)
        } catch {
            discard(temp)
            throw error
        }
    }

    /// Writes `data` to a new mode-600 temp file next to `url` and returns its URL.
    ///
    /// The caller validates the temp file, then calls ``install(_:at:)`` or ``discard(_:)``.
    ///
    /// - Parameters:
    ///   - data: The contents.
    ///   - url: The final destination; the temp file is created in its directory.
    ///   - createDirectory: Creates a missing parent directory with mode 700.
    /// - Returns: The temp file's URL.
    /// - Throws: ``SecureFileError`` when the file cannot be created or written.
    public func writeTemporary(_ data: Data, besides url: URL, createDirectory: Bool = true) throws -> URL {
        let directory = url.deletingLastPathComponent()
        if createDirectory, !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw SecureFileError.createDirectory(directory.path, String(describing: error))
            }
        }
        let temp = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SecureFileError.posix("open", temp.path, errno) }
        var failure: SecureFileError?
        // The umask can only narrow the mode, but fchmod makes 600 explicit.
        if fchmod(fd, 0o600) != 0 { failure = .posix("fchmod", temp.path, errno) }
        if failure == nil {
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        failure = .posix("write", temp.path, errno)
                        return
                    }
                    offset += written
                }
            }
        }
        if failure == nil, fsync(fd) != 0 { failure = .posix("fsync", temp.path, errno) }
        Darwin.close(fd)
        if let failure {
            unlink(temp.path)
            throw failure
        }
        return temp
    }

    /// Renames a temp file from ``writeTemporary(_:besides:createDirectory:)`` over `url`.
    ///
    /// - Parameters:
    ///   - temp: The temp file.
    ///   - url: The destination.
    /// - Throws: ``SecureFileError`` when the rename fails.
    public func install(_ temp: URL, at url: URL) throws {
        guard rename(temp.path, url.path) == 0 else { throw SecureFileError.posix("rename", url.path, errno) }
        // rename keeps the temp file's mode; re-assert it in case the destination was a hard link target.
        chmod(url.path, 0o600)
    }

    /// Deletes a temp file that will not be installed.
    public func discard(_ temp: URL) {
        unlink(temp.path)
    }
}

/// Why a ``SecureFileWriter`` call failed.
public enum SecureFileError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A system call failed: operation, path, errno.
    case posix(String, String, Int32)
    /// The parent directory could not be created.
    case createDirectory(String, String)

    public var description: String {
        switch self {
        case .posix(let operation, let path, let code):
            return "\(operation) \(path): \(String(cString: strerror(code)))"
        case .createDirectory(let path, let reason):
            return "mkdir \(path): \(reason)"
        }
    }
}
