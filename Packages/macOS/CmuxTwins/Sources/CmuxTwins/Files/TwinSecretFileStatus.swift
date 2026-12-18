import Darwin
import Foundation

/// A secret file's metadata: never its contents.
///
/// Mirrors the gatekeeper's `{path, set, mode_ok, mtime}`.
public struct TwinSecretFileStatus: Sendable, Equatable {
    /// The file's absolute path (empty when not configured).
    public var path: String
    /// Whether something exists at the path.
    public var isSet: Bool
    /// Regular file (not a symlink) with no group or other permissions.
    public var modeOK: Bool
    /// Last modification time.
    public var modified: Date?

    /// Creates a status.
    public init(path: String, isSet: Bool, modeOK: Bool, modified: Date?) {
        self.path = path
        self.isSet = isSet
        self.modeOK = modeOK
        self.modified = modified
    }

    /// Reads the status with `lstat` only; the file is never opened.
    public static func probe(path: String) -> TwinSecretFileStatus {
        guard !path.isEmpty else { return TwinSecretFileStatus(path: path, isSet: false, modeOK: false, modified: nil) }
        var info = stat()
        guard lstat(path, &info) == 0 else { return TwinSecretFileStatus(path: path, isSet: false, modeOK: false, modified: nil) }
        let regular = (info.st_mode & S_IFMT) == S_IFREG
        let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
        return TwinSecretFileStatus(path: path, isSet: true, modeOK: regular && (info.st_mode & 0o077) == 0, modified: modified)
    }

    /// Parses `{path, set, mode_ok, mtime}` as returned by `secret.mjs` and `admin/config`.
    public init?(json: JSONValue) {
        guard let path = json["path"]?.stringValue else { return nil }
        self.init(path: path, isSet: json["set"]?.boolValue ?? false, modeOK: json["mode_ok"]?.boolValue ?? false, modified: json["mtime"]?.dateValue)
    }
}
