import Darwin
import Foundation

/// Creates or vets a new twin's runtime directory.
///
/// `/Users/Shared` is world-writable (sticky), so another account can create
/// `/Users/Shared/work-twin-<id>` first and keep the power to rename or
/// replace what the gatekeeper puts there (slot settings included). The
/// directory is therefore created by the app with `mkdir(path, 0700)`, then
/// opened to 0755; if it already exists it must be the user's own, empty,
/// without an ACL, and not writable by group or others.
public struct TwinRuntimeDirectory: Sendable {
    /// Why a runtime directory is refused.
    public enum Problem: Error, Sendable, Equatable, Hashable {
        /// Exists but is not a directory (or is a symlink).
        case notDirectory
        /// Owned by another uid.
        case notOwned(UInt32)
        /// Not empty.
        case notEmpty
        /// Has an extended ACL.
        case hasACL
        /// Writable by group or others.
        case writableByOthers
        /// The parent directory does not exist (no intermediate directories are created).
        case parentMissing
        /// Another error (errno).
        case failed(Int32)
    }

    private let uid: uid_t

    /// Creates the helper for the current user.
    public init(uid: uid_t = getuid()) {
        self.uid = uid
    }

    /// Problems with an existing directory at `path` (empty when it is acceptable or absent).
    public func problems(at path: String) -> [Problem] {
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT ? [] : [.failed(errno)] }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return [.notDirectory] }
        var problems: [Problem] = []
        if info.st_uid != uid { problems.append(.notOwned(info.st_uid)) }
        if info.st_mode & (S_IWGRP | S_IWOTH) != 0 { problems.append(.writableByOthers) }
        if let acl = acl_get_file(path, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            problems.append(.hasACL)
        } else if errno != ENOENT {
            problems.append(.failed(errno))
        }
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: path), !entries.isEmpty { problems.append(.notEmpty) }
        return problems
    }

    /// Creates `path` (0700, then 0755) or accepts an existing directory that passes ``problems(at:)``.
    ///
    /// - Throws: The first ``Problem``.
    public func prepare(_ path: String) throws {
        if mkdir(path, 0o700) == 0 {
            // Created by us, so nobody else could have put anything inside yet.
            guard chmod(path, 0o755) == 0 else { throw Problem.failed(errno) }
            return
        }
        switch errno {
        case EEXIST:
            if let first = problems(at: path).first { throw first }
        case ENOENT:
            throw Problem.parentMissing
        default:
            throw Problem.failed(errno)
        }
    }
}
