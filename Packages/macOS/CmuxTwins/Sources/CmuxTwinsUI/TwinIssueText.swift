import CmuxTwins
import Foundation

/// Localized text for issues, notices, conflicts and state words.
struct TwinIssueText {
    static func describe(_ issue: TwinAdminIssue) -> String {
        switch issue {
        case .script(let failure) where failure.isIntegrityRefusal:
            return integrityHeadline(failure)
                + (failure.problems.isEmpty ? "" : "\n" + failure.problems.prefix(8).joined(separator: "\n") + (failure.problems.count > 8 ? "\n…" : ""))
        case .script(let failure):
            return describe(scriptCode: failure.code, script: failure.script)
                + (failure.problems.isEmpty ? "" : "\n" + failure.problems.prefix(8).joined(separator: "\n") + (failure.problems.count > 8 ? "\n…" : ""))
        case .api(let error):
            return describe(api: error)
        case .keychain(let status):
            return String(format: String(localized: "twins.issue.keychain", defaultValue: "Keychain error (%@).", bundle: .module), String(status))
        case .registry(let error):
            switch error {
            case .permissionsTooOpen(let mode):
                return String(format: String(localized: "twins.issue.registryMode", defaultValue: "twins.json has mode %@; it must be 600. Not loaded.", bundle: .module), String(mode, radix: 8))
            case .notRegularFile:
                return String(localized: "twins.issue.registrySymlink", defaultValue: "twins.json is not a regular file (symlink?). Not loaded.", bundle: .module)
            case .wrongOwner:
                return String(localized: "twins.issue.registryOwner", defaultValue: "twins.json is owned by another user. Not loaded.", bundle: .module)
            case .malformed:
                return String(localized: "twins.issue.registryMalformed", defaultValue: "twins.json is not valid.", bundle: .module)
            case .invalidEntry(let id):
                return String(format: String(localized: "twins.issue.registryEntry", defaultValue: "Twin “%@” in twins.json has invalid fields.", bundle: .module), id)
            case .unreadable(let reason):
                return String(format: String(localized: "twins.issue.registryUnreadable", defaultValue: "Cannot read twins.json: %@", bundle: .module), reason)
            }
        case .configRejected(let errors):
            return String(localized: "twins.issue.configRejected", defaultValue: "check-config rejected the config; nothing was written.", bundle: .module)
                + (errors.isEmpty ? "" : "\n" + errors.joined(separator: "\n"))
        case .configNotOwned(let path):
            return String(format: String(localized: "twins.issue.configNotOwned", defaultValue: "%@ is not owned by the current user; the gatekeeper refuses to load it.", bundle: .module), path)
        case .process(let error):
            switch error {
            case .executableMissing(let path):
                return String(format: String(localized: "twins.issue.noExecutable", defaultValue: "Cannot run %@ (missing or not executable).", bundle: .module), path)
            default:
                return String(localized: "twins.issue.launch", defaultValue: "Could not start the script.", bundle: .module)
            }
        case .invalidEntry:
            return String(localized: "twins.issue.invalidEntry", defaultValue: "Some fields are invalid.", bundle: .module)
        case .codeUntrusted(let problems):
            return String(localized: "twins.issue.codeUntrusted", defaultValue: "Refused to run work-twin's scripts: someone other than you could modify the code or node. Redeploy a user-only copy: see work-twin docs/install.md, section 0.", bundle: .module)
                + "\n" + problems.prefix(8).map(describe).joined(separator: "\n")
                + (problems.count > 8 ? "\n…" : "")
        case .runtimeDir(let problem):
            return describe(runtimeDir: problem)
        case .other(let text):
            return text
        }
    }

    /// Exit 3 always reads as "code directory unsafe, redeploy", whichever script hit it.
    static func integrityHeadline(_ failure: TwinScriptFailure) -> String {
        let code = ["config_dir_unsafe", "node_unsafe"].contains(failure.code) ? failure.code : "code_dir_unsafe"
        return describe(scriptCode: code, script: failure.script)
    }

    static func describe(_ problem: TwinPathProblem) -> String {
        let why: String
        switch problem.reason {
        case .wrongOwner(let uid): why = String(format: String(localized: "twins.trust.owner", defaultValue: "owned by uid %@", bundle: .module), String(uid))
        case .otherWritable: why = String(localized: "twins.trust.other", defaultValue: "writable by others", bundle: .module)
        case .groupWritable(let gid): why = String(format: String(localized: "twins.trust.group", defaultValue: "writable by group %@", bundle: .module), String(gid))
        case .aclGrantsWrite(let who): why = String(format: String(localized: "twins.trust.acl", defaultValue: "ACL lets %@ write or delete", bundle: .module), who)
        case .aclUnreadable: why = String(localized: "twins.trust.aclUnreadable", defaultValue: "ACL could not be read", bundle: .module)
        case .unreadable(let code): why = String(cString: strerror(code))
        case .tooManyEntries: why = String(localized: "twins.trust.tooMany", defaultValue: "too many files to check", bundle: .module)
        case .symlinkInCode: why = String(localized: "twins.trust.symlink", defaultValue: "symbolic link inside the code directory", bundle: .module)
        }
        return problem.path + ": " + why
    }

    static func describe(runtimeDir problem: TwinRuntimeDirectory.Problem) -> String {
        switch problem {
        case .notDirectory: return String(localized: "twins.runtime.notDir", defaultValue: "The runtime path exists and is not a directory.", bundle: .module)
        case .notOwned(let uid): return String(format: String(localized: "twins.runtime.notOwned", defaultValue: "The runtime directory already exists and belongs to uid %@.", bundle: .module), String(uid))
        case .notEmpty: return String(localized: "twins.runtime.notEmpty", defaultValue: "The runtime directory already exists and is not empty.", bundle: .module)
        case .hasACL: return String(localized: "twins.runtime.acl", defaultValue: "The runtime directory has an ACL.", bundle: .module)
        case .writableByOthers: return String(localized: "twins.runtime.writable", defaultValue: "The runtime directory is writable by group or others.", bundle: .module)
        case .parentMissing: return String(localized: "twins.runtime.parent", defaultValue: "The runtime directory's parent does not exist.", bundle: .module)
        case .failed(let code): return String(cString: strerror(code))
        }
    }

    static func describe(api: TwinAPIError) -> String {
        switch api {
        case .notLoopback: return String(localized: "twins.issue.notLoopback", defaultValue: "Refused: the API address is not 127.0.0.1.", bundle: .module)
        case .badPort: return String(localized: "twins.issue.badPort", defaultValue: "Invalid API port.", bundle: .module)
        case .noToken: return String(localized: "twins.issue.noToken", defaultValue: "No admin token in the keychain. Create one under Secrets & Channels.", bundle: .module)
        case .instanceNotVerified: return String(localized: "twins.issue.instance", defaultValue: "The process on the API port did not prove it is this gatekeeper; no token was sent.", bundle: .module)
        case .unreachable: return String(localized: "twins.issue.unreachable", defaultValue: "The gatekeeper API is not reachable.", bundle: .module)
        case .tooLarge, .badResponse: return String(localized: "twins.issue.badResponse", defaultValue: "Unexpected response from the gatekeeper.", bundle: .module)
        case .http(let status, let code):
            switch code {
            case "token_revoked": return String(localized: "twins.issue.tokenRevoked", defaultValue: "This token has been revoked.", bundle: .module)
            case "unauthorized": return String(localized: "twins.issue.unauthorized", defaultValue: "The gatekeeper rejected the admin token (unauthorized). Generate a new one under Secrets & Channels.", bundle: .module)
            case "identity_not_whitelisted": return String(localized: "twins.issue.identity", defaultValue: "api:fleet-admin is not in any person's ids. Add it to the owner and restart the gatekeeper.", bundle: .module)
            case "owner_only": return String(localized: "twins.issue.ownerOnly", defaultValue: "api:fleet-admin does not belong to the owner.", bundle: .module)
            case "rate_limited": return String(localized: "twins.issue.rateLimited", defaultValue: "Rate limited by the gatekeeper; try again in a minute.", bundle: .module)
            default: return "HTTP \(status): \(code)"
            }
        }
    }

    static func describe(scriptCode code: String, script: String) -> String {
        let known: String?
        switch code {
        case "path_not_a_secret_field": known = String(localized: "twins.issue.notSecretField", defaultValue: "That path is not a secret field of the saved config. Change paths on the Config tab first.", bundle: .module)
        case "parent_dir_unsafe": known = String(localized: "twins.issue.parentUnsafe", defaultValue: "The secret's folder is missing or writable by others.", bundle: .module)
        case "target_is_symlink": known = String(localized: "twins.issue.symlink", defaultValue: "The secret file is a symlink; refused.", bundle: .module)
        case "target_not_regular_file": known = String(localized: "twins.issue.notRegular", defaultValue: "The secret path is not a regular file.", bundle: .module)
        case "empty_secret": known = String(localized: "twins.issue.emptySecret", defaultValue: "The secret is empty.", bundle: .module)
        case "too_large": known = String(localized: "twins.issue.tooLarge", defaultValue: "The secret is too large (64 KB max).", bundle: .module)
        case "config_invalid": known = String(localized: "twins.issue.configInvalid", defaultValue: "The config could not be loaded.", bundle: .module)
        case "plist_missing": known = String(localized: "twins.issue.plistMissing", defaultValue: "launchd plist not installed.", bundle: .module)
        case "launchctl_failed": known = String(localized: "twins.issue.launchctl", defaultValue: "launchctl failed.", bundle: .module)
        case "node_bad_name", "node_not_regular_file", "node_not_executable", "node_must_be_absolute":
            known = String(localized: "twins.issue.node", defaultValue: "The node path is not an executable named node.", bundle: .module)
        case "timeout": known = String(localized: "twins.issue.timeout", defaultValue: "The script timed out.", bundle: .module)
        case "config_dir_unsafe": known = String(localized: "twins.issue.configDirUnsafe", defaultValue: "The config's directory can be modified by someone else (config_dir_unsafe); launchd install refused.", bundle: .module)
        case "node_unsafe": known = String(localized: "twins.issue.nodeUnsafe", defaultValue: "node or a directory above it can be modified by someone else (node_unsafe); launchd install refused.", bundle: .module)
        case "code_dir_unsafe": known = String(localized: "twins.issue.codeDirUnsafe", defaultValue: "Code directory unsafe: redeploy (work-twin docs/install.md, section 0). The gatekeeper's integrity check (code_dir_unsafe) found that someone else can modify its code:", bundle: .module)
        default: known = nil
        }
        return "\(script): " + (known ?? code)
    }

    static func describe(_ outcome: TwinUnisolateOutcome, slot: String) -> String {
        switch outcome {
        case .released(let was):
            return was
                ? String(format: String(localized: "twins.slots.released", defaultValue: "%@: isolation lifted.", bundle: .module), slot)
                : String(format: String(localized: "twins.slots.notIsolated", defaultValue: "%@ was not isolated.", bundle: .module), slot)
        case .processesRemain(let pids):
            return String(format: String(localized: "twins.slots.processesRemain", defaultValue: "%@: claude processes are still running (pid %@). Isolation kept.", bundle: .module), slot, pids.map(String.init).joined(separator: ", "))
        case .cannotConfirm(let reason):
            let why: String
            switch reason {
            case "no_session_id": why = String(localized: "twins.slots.reason.noSession", defaultValue: "the session id is unknown", bundle: .module)
            case "ps_failed": why = String(localized: "twins.slots.reason.ps", defaultValue: "the process list could not be read", bundle: .module)
            default: why = reason
            }
            return String(format: String(localized: "twins.slots.cannotConfirm", defaultValue: "%@: cannot confirm no process remains (%@). Isolation kept.", bundle: .module), slot, why)
        case .slotBusy(let task):
            return String(format: String(localized: "twins.slots.busy", defaultValue: "%@ is still used by task #%@. Isolation kept.", bundle: .module), slot, task.map(String.init) ?? "?")
        case .failed(let code):
            return "\(slot): \(code)"
        }
    }

    static func describe(_ conflict: TwinWizardModel.Conflict) -> String {
        switch conflict {
        case .invalid(let issue):
            switch issue {
            case .badID: return String(localized: "twins.conflict.badID", defaultValue: "Id: 1–32 lowercase letters, digits or “-”.", bundle: .module)
            case .emptyName: return String(localized: "twins.conflict.emptyName", defaultValue: "Name is required.", bundle: .module)
            case .pathNotAbsolute(let field): return String(format: String(localized: "twins.conflict.path", defaultValue: "%@ must be an absolute path.", bundle: .module), field)
            case .badPort: return String(localized: "twins.conflict.badPortRange", defaultValue: "Port must be 1024–65535.", bundle: .module)
            case .badLabel: return String(localized: "twins.conflict.badLabel", defaultValue: "launchd label: letters, digits, “.” and “-” only.", bundle: .module)
            case .nodeNotNamedNode: return String(localized: "twins.conflict.nodeName", defaultValue: "node path must end in “/node”.", bundle: .module)
            case .codeDirInWorkspace: return String(localized: "twins.conflict.codeInWorkspace", defaultValue: "The code directory must not be under /Users/Shared/LocalDev (the builder account can write there). Use the deployed copy, e.g. /Users/Shared/work-twin/code.", bundle: .module)
            }
        case .idInRegistry: return String(localized: "twins.conflict.id", defaultValue: "A twin with this id already exists.", bundle: .module)
        case .portInRegistry(let name): return String(format: String(localized: "twins.conflict.portRegistry", defaultValue: "Port already used by twin “%@”.", bundle: .module), name)
        case .portInUse: return String(localized: "twins.conflict.portInUse", defaultValue: "Port is in use on 127.0.0.1 or ::1.", bundle: .module)
        case .labelInRegistry(let name): return String(format: String(localized: "twins.conflict.labelRegistry", defaultValue: "launchd label already used by twin “%@”.", bundle: .module), name)
        case .plistExists(let path): return String(format: String(localized: "twins.conflict.plist", defaultValue: "%@ already exists.", bundle: .module), path)
        case .labelLoaded: return String(localized: "twins.conflict.loaded", defaultValue: "launchd already has a job with this label.", bundle: .module)
        case .runtimeDirInRegistry(let name): return String(format: String(localized: "twins.conflict.dirRegistry", defaultValue: "Runtime directory already used by twin “%@”.", bundle: .module), name)
        case .runtimeDirHasConfig: return String(localized: "twins.conflict.dirConfig", defaultValue: "The runtime directory already has a config.json; it will not be overwritten.", bundle: .module)
        case .nodeMissing: return String(localized: "twins.conflict.nodeMissing", defaultValue: "node not found at that path.", bundle: .module)
        case .codeDirMissing: return String(localized: "twins.conflict.codeDir", defaultValue: "work-twin code not found (src/main.js missing).", bundle: .module)
        case .codeUntrusted(let problems): return describe(TwinAdminIssue.codeUntrusted(problems))
        case .runtimeDirUnsafe(let problem): return describe(runtimeDir: problem)
        case .secretPathExists(let path): return String(format: String(localized: "twins.conflict.secretExists", defaultValue: "%@ already exists. A new twin only writes new secret files; to manage an existing twin, import it.", bundle: .module), path)
        case .secretPathRegistered(let path, let name): return String(format: String(localized: "twins.conflict.secretRegistered", defaultValue: "%@ is used by twin “%@”.", bundle: .module), path, name)
        case .registeredConfigUnreadable(let name): return String(format: String(localized: "twins.conflict.registeredUnreadable", defaultValue: "Cannot read the config of twin “%@” to compare secret paths.", bundle: .module), name)
        }
    }

    static func describe(_ problem: TwinImportModel.Problem) -> String {
        switch problem {
        case .invalid(let issue): return describe(TwinWizardModel.Conflict.invalid(issue))
        case .idInRegistry: return describe(TwinWizardModel.Conflict.idInRegistry)
        case .portInRegistry(let name): return describe(TwinWizardModel.Conflict.portInRegistry(name))
        case .labelInRegistry(let name): return describe(TwinWizardModel.Conflict.labelInRegistry(name))
        case .runtimeDirInRegistry(let name): return describe(TwinWizardModel.Conflict.runtimeDirInRegistry(name))
        case .noConfig: return String(localized: "twins.import.noConfig", defaultValue: "No config.json in that runtime directory.", bundle: .module)
        case .configNotOwned: return String(localized: "twins.import.configNotOwned", defaultValue: "config.json is not a regular file owned by you.", bundle: .module)
        case .codeUntrusted(let problems): return describe(TwinAdminIssue.codeUntrusted(problems))
        case .codeDirMissing: return describe(TwinWizardModel.Conflict.codeDirMissing)
        case .nodeMissing: return describe(TwinWizardModel.Conflict.nodeMissing)
        }
    }

    static func secretName(_ field: TwinSecretField) -> String {
        switch field {
        case .levelupToken: return String(localized: "twins.secret.levelup", defaultValue: "LevelUp bot token", bundle: .module)
        case .telegramToken: return String(localized: "twins.secret.telegram", defaultValue: "Telegram bot token", bundle: .module)
        case .telegramWebhookSecret: return String(localized: "twins.secret.webhook", defaultValue: "Telegram webhook secret", bundle: .module)
        case .githubReadToken: return String(localized: "twins.secret.githubRead", defaultValue: "GitHub read-only PAT", bundle: .module)
        case .githubCommentToken: return String(localized: "twins.secret.githubComment", defaultValue: "GitHub comment PAT", bundle: .module)
        case .vaultSSHKey: return String(localized: "twins.secret.vault", defaultValue: "Vault SSH key", bundle: .module)
        }
    }

    static func profileName(_ profile: String) -> String {
        switch profile {
        case "pr-review": return String(localized: "twins.profile.review", defaultValue: "PR review", bundle: .module)
        case "research": return String(localized: "twins.profile.research", defaultValue: "Research", bundle: .module)
        default: return profile
        }
    }

    static func channelName(_ id: String) -> String {
        switch id {
        case "levelup": return "LevelUp"
        case "api": return "API"
        case "telegram": return "Telegram"
        default: return id
        }
    }
}
