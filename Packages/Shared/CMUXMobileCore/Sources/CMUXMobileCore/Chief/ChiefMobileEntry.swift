import Foundation

/// One row of Chief's chat as it crosses the mobile RPC.
///
/// Chief is Fleet's floating chat agent on the Mac. The Mac maps each of its
/// transcript rows to this value; the phone renders it. `kind` stays a raw
/// string so a newer Mac can add row kinds without breaking an older phone,
/// which renders unknown kinds as plain notes (see ``knownKind``).
public struct ChiefMobileEntry: Codable, Sendable, Equatable, Identifiable {
    /// The row kinds a phone knows how to render.
    public enum Kind: String, Sendable, CaseIterable {
        /// The user's message.
        case user
        /// Chief's reply text.
        case chief
        /// A command Chief ran (`status`: running, done, failed).
        case tool
        /// A command waiting for Allow or Deny (`status`: pending, allowed, denied, expired).
        case approval
        /// Something an agent did (`status`: finished, needs-input); `detail` is the workspace title.
        case event
        /// A report another agent or script posted; `detail` is the sender.
        case report
        /// A fact Chief saved.
        case memory
        /// A turn failed.
        case error
    }

    /// The row's stable id (a UUID string on the Mac).
    public var id: String
    /// The row kind's raw value; see ``Kind``.
    public var kind: String
    /// When the row was written.
    public var date: Date
    /// The row's main text (message, command title, approval prompt).
    public var text: String
    /// Secondary text: a command's detail, an event's workspace title, a report's sender.
    public var detail: String?
    /// Lifecycle status for tool, approval, event and memory rows.
    public var status: String?
    /// The answers an approval card offers (for example `Allow`, `Deny`, an Always Allow option).
    public var options: [String]?
    /// The workspace an event or report is about, as a UUID string.
    public var workspaceID: String?
    /// The option the user picked from a reply's choice buttons, when the Mac records one.
    public var choice: String?
    /// Files the user sent with a message (Macs with ``ChiefMobileWire/attachmentsCapability``).
    public var attachments: [ChiefMobileAttachment]?

    /// Creates a row.
    ///
    /// - Parameters:
    ///   - id: The row's stable id.
    ///   - kind: The row kind's raw value.
    ///   - date: When the row was written.
    ///   - text: The main text.
    ///   - detail: Secondary text, if any.
    ///   - status: Lifecycle status, if any.
    ///   - options: Approval answers, if any.
    ///   - workspaceID: The related workspace, if any.
    ///   - choice: The picked choice-button option, if any.
    ///   - attachments: Files sent with a user message, if any.
    public init(
        id: String,
        kind: String,
        date: Date,
        text: String,
        detail: String? = nil,
        status: String? = nil,
        options: [String]? = nil,
        workspaceID: String? = nil,
        choice: String? = nil,
        attachments: [ChiefMobileAttachment]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.date = date
        self.text = text
        self.detail = detail
        self.status = status
        self.options = options
        self.workspaceID = workspaceID
        self.choice = choice
        self.attachments = attachments
    }

    /// The row kind, or `nil` for a kind this build does not know.
    public var knownKind: Kind? { Kind(rawValue: kind) }

    /// Whether this is an approval card still waiting for an answer.
    public var isPendingApproval: Bool {
        knownKind == .approval && status == "pending"
    }

    /// The prefix of an approval option that also saves an allow rule
    /// (mirrors `ChiefAllowRules.alwaysOptionPrefix` on the Mac).
    public static let alwaysOptionPrefix = "always:"

    /// An approval card's Always Allow option, sent back verbatim as the answer.
    public var alwaysAllowOption: String? {
        options?.first { $0.hasPrefix(Self.alwaysOptionPrefix) }
    }

    /// The command prefix the Always Allow option would allow from now on.
    public var alwaysAllowRule: String? {
        alwaysAllowOption.map { String($0.dropFirst(Self.alwaysOptionPrefix.count)) }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case date
        case text
        case detail
        case status
        case options
        case workspaceID = "workspace_id"
        case choice
        case attachments
    }
}
