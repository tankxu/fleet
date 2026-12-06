import Foundation

/// The names and JSON coding of the Chief mobile RPC, shared by Mac and phone.
///
/// Methods (all authorized like every other mobile data-plane call):
/// - `mobile.chief.snapshot` `{limit?}` returns a ``ChiefMobileSnapshot``.
/// - `mobile.chief.send` `{text, attachment_ids?}` sends the user's message (queued while a turn runs).
/// - `mobile.chief.upload` `{upload_id, offset, data_b64, final?, name?}` uploads one chunk of an
///   attachment; the final chunk returns `{attachment: ChiefMobileAttachment}`.
/// - `mobile.chief.attachment.thumbnail` `{id}` returns `{data_b64, mime}` for an image attachment.
/// - `mobile.chief.tasks` returns a ``ChiefMobileTaskList``; the whole list is pushed again on
///   ``tasksChangedTopic`` whenever it changes (hosts with ``tasksCapability``).
/// - `mobile.chief.answer` `{entry_id, choice}` answers a pending approval card.
/// - `mobile.chief.stop` stops the running turn.
///
/// Live updates arrive on the ``changedTopic`` event topic as
/// ``ChiefMobileChange`` payloads. Hosts advertise support with ``capability``.
public struct ChiefMobileWire: Sendable {
    /// The host capability that advertises the Chief RPC.
    public static let capability = "chief.v1"
    /// The event topic carrying ``ChiefMobileChange`` payloads.
    public static let changedTopic = "chief.changed"
    /// Pulls a ``ChiefMobileSnapshot``.
    public static let snapshotMethod = "mobile.chief.snapshot"
    /// Sends a user message.
    public static let sendMethod = "mobile.chief.send"
    /// Answers an approval card.
    public static let answerMethod = "mobile.chief.answer"
    /// Stops the running turn.
    public static let stopMethod = "mobile.chief.stop"
    /// The host capability for sending files and images with a message.
    public static let attachmentsCapability = "chief.attachments.v1"
    /// Uploads one chunk of an attachment.
    public static let uploadMethod = "mobile.chief.upload"
    /// Fetches an image attachment's thumbnail.
    public static let attachmentThumbnailMethod = "mobile.chief.attachment.thumbnail"
    /// The host capability for Chief's task list.
    public static let tasksCapability = "chief.tasks.v1"
    /// Pulls the task list.
    public static let tasksMethod = "mobile.chief.tasks"
    /// The event topic carrying a fresh ``ChiefMobileTaskList``.
    public static let tasksChangedTopic = "chief.tasks.changed"
    /// The most tasks a list carries (newest kept).
    public static let taskListLimit = 100
    /// The default and maximum number of rows a snapshot carries.
    public static let snapshotRowLimit = 200

    /// Creates the coder.
    public init() {}

    /// Encodes a wire value into a JSON object (`[String: Any]`) for a
    /// `JSONSerialization`-based payload.
    ///
    /// - Parameter value: A snapshot or change.
    /// - Returns: The JSON object.
    /// - Throws: When encoding fails.
    public func jsonObject<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: encoder.encode(value))
    }

    /// Decodes a wire value from JSON bytes.
    ///
    /// - Parameters:
    ///   - type: The value type.
    ///   - data: The JSON bytes (an RPC `result` or event payload).
    /// - Returns: The decoded value.
    /// - Throws: When the bytes do not decode.
    public func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try decoder.decode(type, from: data)
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
