import CTwinMembership
import Darwin
import Foundation

/// Why one path on the way to code the app is about to run is not trusted.
public struct TwinPathProblem: Sendable, Equatable, Hashable, CustomStringConvertible {
    /// What is wrong with the path.
    public enum Reason: Sendable, Equatable, Hashable {
        /// Owned by someone other than the user or root (the uid).
        case wrongOwner(UInt32)
        /// Writable by others and not a sticky directory.
        case otherWritable
        /// Writable by a group other than wheel (0) or admin (80) (the gid).
        case groupWritable(UInt32)
        /// An ACL allows writing, deleting or changing it to someone other than the user.
        case aclGrantsWrite(String)
        /// The ACL could not be read (fails closed).
        case aclUnreadable(Int32)
        /// The path could not be resolved or examined (errno).
        case unreadable(Int32)
        /// The directory tree is too large to examine.
        case tooManyEntries
        /// A symbolic link inside the code directory (the gatekeeper refuses these too).
        case symlinkInCode
    }

    /// The path examined.
    public var path: String
    /// The problem.
    public var reason: Reason

    /// Creates a problem.
    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }

    public var description: String {
        switch reason {
        case .wrongOwner(let uid): return "\(path): owner uid \(uid)"
        case .otherWritable: return "\(path): writable by others"
        case .groupWritable(let gid): return "\(path): writable by group \(gid)"
        case .aclGrantsWrite(let who): return "\(path): ACL grants write to \(who)"
        case .aclUnreadable(let code): return "\(path): ACL unreadable (errno \(code))"
        case .unreadable(let code): return "\(path): \(String(cString: strerror(code)))"
        case .tooManyEntries: return "\(path): too many entries to check"
        case .symlinkInCode: return "\(path): symbolic link inside the code directory"
        }
    }
}

/// Decides whether the code the app runs as the user can be changed by anyone else.
///
/// The app runs work-twin's scripts as the user and hands them secrets on
/// stdin; whoever can modify those scripts (or the node binary, or any
/// directory above them) gets the secrets and the user's privileges. The
/// `builder` account runs third-party builds, so a directory it can write,
/// such as anything under `/Users/Shared/LocalDev` (inherited ACL), must
/// never hold code the app executes.
public protocol TwinCodeTrustChecking: Sendable {
    /// Problems with running `script` (if any) from `codeDir` with `nodeBin`; empty means trusted.
    func problems(codeDir: String, script: String?, nodeBin: String) -> [TwinPathProblem]
}

/// The real check, using `stat` and `acl_get_file` (never `ls` output).
///
/// Every path is checked lexically (each ancestor as written, with `lstat`) and
/// after `realpath` (the resolved file and each ancestor). For each:
///
/// - owner is the user or root;
/// - not writable by others, unless it is a directory with the sticky bit;
/// - not group-writable, unless the group is wheel (0) or admin (80);
/// - no ACL `allow` entry grants a write-type right (write/append data, add
///   file or subdirectory, delete, delete child, write attributes, extended
///   attributes or security, change owner) to anyone but the user.
///
/// Scope: `codeDir` and every file and directory below it (except `.git`;
/// no symbolic links allowed there), its ancestors, the script, and
/// `nodeBin`'s real path and its ancestors. Same rules as the gatekeeper's
/// `src/integrity.js`, checked by the app before it starts any script.
public struct TwinCodeTrustCheck: TwinCodeTrustChecking {
    /// Group ids allowed to have group write (wheel, admin).
    public static let trustedGroupIDs: Set<UInt32> = [0, 80]
    /// Upper bound on entries examined below `codeDir`.
    public static let maxEntries = 20_000

    private let uid: uid_t

    /// Creates the check for the current user.
    public init(uid: uid_t = getuid()) {
        self.uid = uid
    }

    public func problems(codeDir: String, script: String?, nodeBin: String) -> [TwinPathProblem] {
        var visited = Set<String>()
        var found: [TwinPathProblem] = []
        func add(_ list: [TwinPathProblem]) { for item in list where !found.contains(item) { found.append(item) } }
        add(checkChain(codeDir, visited: &visited))
        add(checkTree(codeDir, visited: &visited))
        if let script { add(checkChain(script, visited: &visited)) }
        add(checkChain(nodeBin, visited: &visited))
        return found
    }

    /// Checks `path` and every ancestor, both as written and resolved.
    func checkChain(_ path: String, visited: inout Set<String>) -> [TwinPathProblem] {
        var problems: [TwinPathProblem] = []
        // Lexical ancestors: a symlink in a directory someone else can write could be swapped.
        for item in Self.ancestors(of: path).dropFirst() where visited.insert("l:" + item).inserted {
            problems += check(item, followLinks: false)
        }
        guard let resolved = Self.realpath(path) else {
            return problems + [TwinPathProblem(path: path, reason: .unreadable(errno))]
        }
        for item in Self.ancestors(of: resolved) where visited.insert(item).inserted {
            problems += check(item, followLinks: true)
        }
        return problems
    }

    /// Checks every entry below `root` (resolved), skipping `.git`.
    func checkTree(_ root: String, visited: inout Set<String>) -> [TwinPathProblem] {
        guard let resolved = Self.realpath(root) else { return [] }
        var problems: [TwinPathProblem] = []
        var stack = [resolved]
        var count = 0
        while let dir = stack.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
                problems.append(TwinPathProblem(path: dir, reason: .unreadable(errno)))
                continue
            }
            for name in names where name != ".git" {
                count += 1
                if count > Self.maxEntries { return problems + [TwinPathProblem(path: resolved, reason: .tooManyEntries)] }
                let path = dir + "/" + name
                guard visited.insert(path).inserted else { continue }
                var info = stat()
                if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK {
                    problems.append(TwinPathProblem(path: path, reason: .symlinkInCode))
                    continue
                }
                problems += check(path, followLinks: false)
                if (info.st_mode & S_IFMT) == S_IFDIR { stack.append(path) }
            }
        }
        return problems
    }

    /// Checks one path.
    func check(_ path: String, followLinks: Bool) -> [TwinPathProblem] {
        var info = stat()
        let result = followLinks ? stat(path, &info) : lstat(path, &info)
        guard result == 0 else { return [TwinPathProblem(path: path, reason: .unreadable(errno))] }
        var problems: [TwinPathProblem] = []
        if info.st_uid != uid && info.st_uid != 0 { problems.append(TwinPathProblem(path: path, reason: .wrongOwner(info.st_uid))) }
        let type = info.st_mode & S_IFMT
        // A symlink's own mode bits are meaningless on macOS; its owner and parent matter.
        if type == S_IFLNK { return problems }
        if info.st_mode & S_IWOTH != 0, !(type == S_IFDIR && info.st_mode & S_ISVTX != 0) {
            problems.append(TwinPathProblem(path: path, reason: .otherWritable))
        }
        if info.st_mode & S_IWGRP != 0, !Self.trustedGroupIDs.contains(info.st_gid) {
            problems.append(TwinPathProblem(path: path, reason: .groupWritable(info.st_gid)))
        }
        problems += aclProblems(path)
        return problems
    }

    /// Write-type ACL rights granted to anyone but the user.
    func aclProblems(_ path: String) -> [TwinPathProblem] {
        guard let acl = acl_get_file(path, ACL_TYPE_EXTENDED) else {
            // ENOENT: no extended ACL. Anything else: fail closed.
            return errno == ENOENT ? [] : [TwinPathProblem(path: path, reason: .aclUnreadable(errno))]
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let writeRights: [acl_perm_t] = [ACL_WRITE_DATA, ACL_APPEND_DATA, ACL_DELETE, ACL_DELETE_CHILD,
                                         ACL_WRITE_ATTRIBUTES, ACL_WRITE_EXTATTRIBUTES, ACL_WRITE_SECURITY, ACL_CHANGE_OWNER]
        var problems: [TwinPathProblem] = []
        var entry: acl_entry_t?
        var which = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(acl, which, &entry) == 0 {
            which = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            guard acl_get_tag_type(entry, &tag) == 0 else { problems.append(TwinPathProblem(path: path, reason: .aclUnreadable(errno))); continue }
            guard tag == ACL_EXTENDED_ALLOW else { continue }
            var permset: acl_permset_t?
            guard acl_get_permset(entry, &permset) == 0 else { problems.append(TwinPathProblem(path: path, reason: .aclUnreadable(errno))); continue }
            guard writeRights.contains(where: { acl_get_perm_np(permset, $0) == 1 }) else { continue }
            let principal = Self.principal(of: entry)
            if principal.isUser, principal.id == uid { continue }
            problems.append(TwinPathProblem(path: path, reason: .aclGrantsWrite(principal.label)))
        }
        return problems
    }

    private static func principal(of entry: acl_entry_t?) -> (isUser: Bool, id: UInt32, label: String) {
        guard let qualifier = acl_get_qualifier(entry) else { return (false, UInt32.max, "unknown") }
        defer { acl_free(qualifier) }
        var id: id_t = 0
        var type: Int32 = 0
        let ok = mbr_uuid_to_id(qualifier.assumingMemoryBound(to: UInt8.self), &id, &type) == 0
        guard ok else { return (false, UInt32.max, "unknown") }
        if type == ID_TYPE_UID {
            let name = getpwuid(id).flatMap { String(cString: $0.pointee.pw_name) } ?? String(id)
            return (true, id, "user:\(name)")
        }
        let name = getgrgid(id).flatMap { String(cString: $0.pointee.gr_name) } ?? String(id)
        return (false, id, "group:\(name)")
    }

    /// `path` and each ancestor up to `/`, deepest first.
    static func ancestors(of path: String) -> [String] {
        var result: [String] = []
        var current = path
        while true {
            result.append(current)
            if current == "/" || current.isEmpty { break }
            let parent = (current as NSString).deletingLastPathComponent
            current = parent.isEmpty ? "/" : parent
        }
        return result
    }

    static func realpath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// The trust check refused to run code.
public struct TwinCodeTrustFailure: Error, Sendable, Equatable {
    /// What was wrong.
    public var problems: [TwinPathProblem]
}
