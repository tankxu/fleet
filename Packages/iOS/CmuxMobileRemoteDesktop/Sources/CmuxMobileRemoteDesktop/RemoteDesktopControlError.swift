public import Foundation

/// A remote desktop request the Mac refused, with its error code.
public struct RemoteDesktopControlError: Error, Sendable, Equatable {
    /// `permission_denied`, `not_found`, `start_failed`, `unsupported`, or another Mac code.
    public var code: String?
    /// The Mac's own message (English), shown only for codes the phone does not know.
    public var message: String

    public init(code: String?, message: String) {
        self.code = code
        self.message = message
    }
}
